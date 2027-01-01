import CoreModels
@testable import AppShell
@testable import CoreUI
@testable import FeatureLiveTV
import FeatureLiveTVCore
import Observation
import SwiftUI
import UIKit
import Vision
import XCTest

@MainActor
final class LiveTVInitialLoadingHostedTests: XCTestCase {
    func testGlassGuideKeepsArtworkAndLogosOutOfTheHeroAndNeverMovesTheText() async throws {
        let size = CGSize(width: 320, height: 180)
        func png(_ color: UIColor) throws -> Data {
            try XCTUnwrap(UIGraphicsImageRenderer(size: size).image { context in
                color.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }.pngData())
        }
        let server = try LibraryArtworkServer(images: ["programme": png(.blue), "logo": png(.red)])
        defer { server.stop() }
        let port = try await server.start()
        let art = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/programme/\(UUID())"))
        let logo = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/logo/\(UUID())"))
        for url in [art, logo] {
            let decoded = await ArtworkImageCache.shared.image(for: url, variant: .original)
            XCTAssertNotNil(decoded)
        }
        let channel = LiveTVChannel(id: "city", number: 1, name: "City News", category: "Local",
                                             symbol: "tv", accent: 0, source: .iptv, tagline: "", logoURL: logo)
        let layout = LiveTVPreviewLayout(size: CGSize(width: 1920, height: 1080))
        let now = Date()
        var firstTextBounds: [CGRect]?
        let glass = PrototypeGlassHeroInputs(headingTitle: "My Channels",
            isHeadingOpen: false, openHeading: {}, isPlaying: false, now: now, isFavorite: false,
            toggleFavorite: {}, info: {})
        for url in [art as URL?, nil, logo] {
            let program = LiveTVProgram(id: "news", channelID: channel.id, title: "Evening News", subtitle: "",
                start: now, end: now.addingTimeInterval(1800), details: .init(artworkURL: url))
            let hero = LiveTVPreviewHero(channel: channel, program: program, layout: layout, watch: {}, glass: glass)
                .environment(\.themePalette, .dark).environment(\.colorScheme, .dark).background(.black)
            let image = try XCTUnwrap(ImageRenderer(content: hero).cgImage)
            // The glass hero leaves the area above the heading clear for the playing picture.
            let point = CGPoint(x: layout.heroArtworkSize.width / 2, y: layout.heroHeight / 3)
            let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            func sample(_ image: CGImage) throws -> (red: UInt8, blue: UInt8) {
                let pixel = try XCTUnwrap(image.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1))))
                context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                let rgb = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
                return (rgb[0], rgb[2])
            }
            let pixel = try sample(image)
            XCTAssertLessThan(pixel.red, 10, "A logo must never fill the glass hero.")
            XCTAssertLessThan(pixel.blue, 10)
            if url == art {
                // Positive control: the same programme still renders in the artwork-bearing info bar.
                let bar = LiveTVPreviewHero(channel: channel, program: program, layout: layout, watch: {})
                    .environment(\.themePalette, .dark).background(.black)
                let control = try sample(XCTUnwrap(ImageRenderer(content: bar).cgImage))
                XCTAssertGreaterThan(control.blue, 220)
            }
            let request = VNRecognizeTextRequest()
            try VNImageRequestHandler(cgImage: image).perform([request])
            let bounds = try XCTUnwrap(request.results).filter { $0.boundingBox.midX > 0.5 }.map(\.boundingBox)
            XCTAssertFalse(bounds.isEmpty)
            if let firstTextBounds { XCTAssertEqual(bounds, firstTextBounds) } else { firstTextBounds = bounds }
            XCTAssertEqual(CGFloat(image.height), layout.heroHeight, accuracy: 1)
        }
    }

    func testGuideHeroEndsAtItsLastVisibleLineWithOrWithoutListings() throws {
        let channel = LiveTVChannel(id: "city", number: 1, name: "City News", category: "Local",
                                             symbol: "tv", accent: 0, source: .iptv, tagline: "")
        let now = Date()
        let layout = LiveTVPreviewLayout(size: CGSize(width: 1920, height: 1080), glass: .hd1080)
        let glass = PrototypeGlassHeroInputs(headingTitle: "My Channels",
            isHeadingOpen: false, openHeading: {}, isPlaying: false, now: now, isFavorite: false,
            toggleFavorite: {}, info: {})
        func program(_ summary: String?, upcoming: Bool = false) -> LiveTVProgram {
            let start = upcoming ? now.addingTimeInterval(1800) : now
            return .init(id: "news", channelID: channel.id, title: "Evening News", subtitle: "",
                         start: start, end: start.addingTimeInterval(1800), details: .init(description: summary))
        }
        let longSummary = "The evening edition visits local neighborhoods for a closer look at the stories making news across the city today."
        for listing in [nil, program(nil), program("News from across the city."), program(longSummary),
                        program(nil, upcoming: true)] {
            let hero = LiveTVPreviewHero(channel: channel, program: listing, layout: layout, watch: {}, glass: glass)
                .environment(\.liveTVGlassLayout, layout.glass)
                .environment(\.themePalette, .dark)
                .environment(\.colorScheme, .dark)
                .background(.black)
            let image = try XCTUnwrap(ImageRenderer(content: hero).cgImage)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.minimumTextHeight = 0.01
            try VNImageRequestHandler(cgImage: image).perform([request])
            // Only the right column belongs to the programme; the left heading shares the action row.
            let lines = try XCTUnwrap(request.results).filter { $0.boundingBox.midX > 0.5 }
            let text = lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            XCTAssertTrue(text.contains(listing?.title ?? "No guide information"), text)
            if let summary = listing?.details?.description {
                XCTAssertTrue(text.contains(String(summary.prefix(20))), text)
            }
            if let listing {
                let timing = listing.start > now ? ":" : "30m left"
                XCTAssertTrue(text.contains(timing), "Programme timing must remain visible: \(text)")
            }
            // Vision measures up from the bottom. Watch ends the glass hero; the last metadata
            // line sits 26 points above its 60-point row, even when the summary wraps.
            let height = CGFloat(image.height)
            let watch = try XCTUnwrap(lines.first { $0.topCandidates(1).first?.string.contains("Watch") == true }, text)
            let rowBottom = PrototypeGlassHero.bottomInset(layout.glass)
            let rowHeight = layout.glass.ui(PrototypeGlassHero.buttonHeight)
            XCTAssertLessThan(abs(watch.boundingBox.midY * height - rowBottom - rowHeight / 2), 16, text)
            let metadata = lines.filter { $0.boundingBox.midY * height > rowBottom + rowHeight }
            let lastInk = try XCTUnwrap(metadata.map(\.boundingBox.minY).min(), text) * height
            let gap = lastInk - (rowBottom + rowHeight + layout.glass.ui(26))
            XCTAssertLessThan(abs(gap), 16, text)
            XCTAssertEqual(CGFloat(image.height), layout.heroHeight, accuracy: 1,
                           "Changing metadata must not move the guide underneath.")
        }
    }

    func testSavedLibraryChannelsNeverShowSetupWhileTheirCatalogIsPending() async throws {
        try await exerciseLoading(pinned: false)
    }

    func testLegacyPreloadPublishesCatalogBeforeMountingGuideAndRetainsItAfterVisit() async throws {
        try await exerciseLoading(pinned: false, preload: true)
    }

    func testPinnedRailKeepsLiveTVInPlaceAcrossLoadingStages() async throws {
        try await exerciseLoading(pinned: true)
    }

    func testPinnedRailKeepsLiveTVInPlaceWhenContainerSafeAreaSettles() async throws {
        try await exerciseLoading(pinned: true, changesSafeArea: true)
    }

    func testRetainedDestinationPreloadsOnlyWhenAllowedAndRetainsOnReentry() async throws {
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        for preloads in [false, true] {
            let state = RetainedLiveTVMountState()
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: RetainedLiveTVMountFixture(
                state: state, preloads: preloads
            ))
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
                previous?.makeKeyAndVisible()
            }
            if preloads {
                try await waitForMounts(1, state: state)
            } else {
                try await Task.sleep(for: RetainedLiveTVDestination<Color>.preloadDelay + .milliseconds(100))
                XCTAssertEqual(state.mounts, 0)
            }
            state.isActive = true
            try await waitForMounts(1, state: state)
            state.isActive = false
            await Task.yield()
            window.layoutIfNeeded()
            state.isActive = true
            await Task.yield()
            window.layoutIfNeeded()
            XCTAssertEqual(state.mounts, 1, "Re-entry must retain the mounted destination")
        }
    }

    func testSelectingLiveTVBypassesPendingHomePreload() async throws {
        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let state = RetainedLiveTVMountState()
        let window = UIWindow(windowScene: scene)
        let waiting = expectation(description: "Optional preload waiting for Home")
        window.rootViewController = UIHostingController(rootView: RetainedLiveTVMountFixture(
            state: state, preloads: true, waitForPreload: {
                waiting.fulfill()
                try await Task.sleep(for: .seconds(30))
            }
        ))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        await fulfillment(of: [waiting], timeout: 6)
        XCTAssertEqual(state.mounts, 0)
        state.isActive = true
        try await waitForMounts(1, state: state)
    }

    private func waitForMounts(_ expected: Int, state: RetainedLiveTVMountState) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while state.mounts != expected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(state.mounts, expected)
    }

    private func exerciseLoading(pinned: Bool, changesSafeArea: Bool = false, preload: Bool = false) async throws {
        let profileID = ProfileStore.defaultProfileID
        let definitions = InitialLibraryDefinitions()
        let cache = LibraryChannelSnapshotStore(databaseURL: nil)
        let context = LibraryChannelProviderContext(
            accountID: "account", authorizationID: "fixture",
            provider: InitialLibraryProvider(), allowedLibraryIDs: ["library"]
        )
        let prepared = LibraryChannelService(profileID: profileID, store: definitions, snapshotStore: cache)
        prepared.setContexts([context])
        try await prepared.load()
        let now = Date()
        let preview = try await prepared.preview(
            recipe: LibraryChannelRecipe(name: "Saved movie channel",
                                         libraries: [.init(accountID: "account", libraryID: "library")],
                                         includesEpisodes: false),
            at: now
        )
        _ = try await prepared.publish(preview, at: now)
        let cold = LibraryChannelService(profileID: profileID, store: definitions, snapshotStore: cache)
        cold.setContexts([context])
        XCTAssertFalse(cold.isLoaded)

        let scene = try await foregroundScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let sources = InitialEmptySources()
        let name = "LiveTVInitialLoading.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let viewSettings = LiveTVViewSettingsStore(defaults: defaults)
        viewSettings.save(.init(hasChosenAutoPreview: true, startsWithCategories: false))
        let approval = LiveTVSourceApprovalContext(
            profile: Profile(id: profileID, name: "Fixture"), parentalPIN: nil, activeAccountIDs: ["account"]
        )
        let geometry = LiveTVLoadingGeometry()
        let home = HomeLiveTVModel(profileID: profileID)
        func page(active: Bool) -> some View {
            let guide = LiveTVView(
                isActive: active, preloadsCatalog: preload,
                viewSettingsStore: viewSettings,
                sourceStore: sources,
                onExpandedChange: geometry.setNavigationSuppressed,
                profileID: profileID, preferencesNamespace: name,
                libraryService: cold,
                libraryHistory: LibraryChannelHistorySettings(defaults: defaults),
                sourceApprovalContext: { approval },
                homeModel: preload ? home : nil, homeAuthorizationID: "fixture"
            ) { _ in Color.black }
            return LiveTVPinnedLoadingFixture(pinned: pinned, geometry: geometry, content: guide)
                .environment(\.plozzHardwareTier, preload ? .legacy : .standard)
                .environment(\.observesLiveTVLayout, true)
                .environment(\.themePalette, .dark)
                .environment(\.colorScheme, .dark)
        }
        let host = UIHostingController(rootView: page(active: !preload))
        window.rootViewController = host
        window.makeKeyAndVisible()
        let sampling = Task { @MainActor in
            while !Task.isCancelled {
                geometry.recordPresentation(in: window)
                do { try await Task.sleep(for: .milliseconds(16)) }
                catch { return }
            }
        }
        defer {
            sampling.cancel()
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: name)
        }
        if preload {
            let route = HomeLiveTVRoute(profileID: profileID, channelID: "old", sourceID: "old",
                                        sourceAuthorizationID: "old", serverAuthorizationID: "fixture")
            home.publish(.init(channels: [.init(route: route, name: "Old", sourceName: "Old", number: 1)]))
            try await cold.load()
            geometry.cacheReady = true
            let deadline = ContinuousClock.now + .seconds(5)
            while !home.snapshot.isEmpty, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(home.snapshot.isEmpty)
            window.layoutIfNeeded()
            geometry.recordPresentation(in: window)
            XCTAssertNil(geometry.guide)
            XCTAssertNil(geometry.presentedFrames["content"])
            host.rootView = page(active: true)
            let visibleDeadline = ContinuousClock.now + .seconds(5)
            while geometry.guide?.visibleCells.first == nil, ContinuousClock.now < visibleDeadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let guide = try XCTUnwrap(geometry.guide)
            XCTAssertTrue(try text(in: window).contains("Saved movie channel"))
            host.rootView = page(active: false)
            window.layoutIfNeeded()
            await Task.yield()
            XCTAssertTrue(guide.window === window)
            host.rootView = page(active: true)
            window.layoutIfNeeded()
            geometry.recordPresentation(in: window)
            XCTAssertTrue(geometry.guide === guide)
            return
        }
        if pinned {
            try await Task.sleep(for: .milliseconds(100))
            try XCTUnwrap(geometry.interaction).requestOpen()
            try await Task.sleep(for: .milliseconds(250))
            geometry.selection = .liveTV
        }
        try await Task.sleep(for: .milliseconds(150))
        if changesSafeArea {
            let regions = host.safeAreaRegions
            host.safeAreaRegions = []
            try await Task.sleep(for: .milliseconds(150))
            host.safeAreaRegions = regions
            try await Task.sleep(for: .milliseconds(150))
        }
        geometry.cacheReady = true
        try await Task.sleep(for: .milliseconds(300))
        window.layoutIfNeeded()
        let pending = try text(in: window)
        XCTAssertFalse(pending.contains("playlist or Xtream"), pending)
        XCTAssertFalse(pending.contains("No channels available"), pending)
        XCTAssertFalse(pending.contains("Loading your channels"), pending)
        XCTAssertFalse(pending.contains("Find your next channel"), pending)
        let skeleton = XCTAttachment(image: DetailTransitionSnapshot.image(of: window))
        skeleton.name = "Live TV loading layout"
        skeleton.lifetime = .keepAlways
        add(skeleton)

        try await cold.load()
        let deadline = ContinuousClock.now + .seconds(5)
        // Vision sometimes lowercases the initial S on the glass guide's channel plate.
        func showsSavedChannel(_ text: String) -> Bool {
            text.localizedCaseInsensitiveContains("Saved movie channel") && text.contains("Fixture movie")
        }
        var loaded = ""
        while ContinuousClock.now < deadline {
            await Task.yield()
            window.layoutIfNeeded()
            loaded = try text(in: window)
            if showsSavedChannel(loaded) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(showsSavedChannel(loaded), loaded)
        XCTAssertFalse(loaded.contains("playlist or Xtream"), loaded)
        let content = XCTAttachment(image: DetailTransitionSnapshot.image(of: window))
        content.name = "Live TV loaded layout"
        content.lifetime = .keepAlways
        add(content)
        if pinned {
            let heroFrames = geometry.frames.filter { $0.key != "page" }
            let heroPresentation = geometry.presentedFrames.filter { $0.key != "page" }
            let rowDeadline = ContinuousClock.now + .seconds(5)
            while geometry.guide?.visibleCells.first == nil, ContinuousClock.now < rowDeadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let cell = try XCTUnwrap(geometry.guide?.visibleCells.first)
            let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
            let owner = try XCTUnwrap(NavigationRailFocusHostController.containing(cell))
            let entry = try XCTUnwrap(try DetailTintFocusProbe.nativeFocusItems(in: window).first { item in
                let frame = try DetailTintFocusProbe.nativeFocusFrame(item, in: window)
                return cell.convert(cell.bounds, to: window).contains(CGPoint(x: frame.midX, y: frame.midY))
            })
            XCTAssertTrue(owner.requestFocus(to: entry, using: system))
            XCTAssertTrue(system.focusedItem === entry)
            try await Task.sleep(for: .milliseconds(350))
            XCTAssertFalse(geometry.navigationSuppressions.contains(true),
                           "Initial browsing focus must not suppress the navigation rail.")
            for history in [geometry.frames, geometry.presentedFrames] {
                let page = try XCTUnwrap(history["page"])
                let first = try XCTUnwrap(page.first)
                for frame in page {
                    XCTAssertEqual(frame.minX, first.minX, accuracy: 1)
                    XCTAssertEqual(frame.width, first.width, accuracy: 1)
                }
            }
            let frames = heroFrames.values.flatMap { $0 }
            XCTAssertTrue(heroFrames.keys.contains("storage"))
            XCTAssertTrue(heroFrames.keys.contains("loading"))
            XCTAssertTrue(heroFrames.keys.contains("content"))
            let positions = frames.map(\.minX)
            let minimum = try XCTUnwrap(positions.min())
            let maximum = try XCTUnwrap(positions.max())
            let history = XCTAttachment(string: String(describing: geometry.frames))
            history.name = "Pinned Live TV mounted frame history"
            history.lifetime = .keepAlways
            add(history)
            XCTAssertEqual(maximum, minimum, accuracy: 1,
                           "Pinned Live TV must not shift between mounted loading/content frames: \(geometry.frames)")
            let widths = frames.map(\.width)
            XCTAssertEqual(try XCTUnwrap(widths.max()), try XCTUnwrap(widths.min()), accuracy: 1,
                           "The guide must not resize when its container's safe area settles.")
            let presentation = heroPresentation.values.flatMap { $0 }.map(\.minX)
            let presentationHistory = XCTAttachment(string: String(describing: geometry.presentedFrames))
            presentationHistory.name = "Pinned Live TV presentation frame history"
            presentationHistory.lifetime = .keepAlways
            add(presentationHistory)
            XCTAssertEqual(try XCTUnwrap(presentation.max()), try XCTUnwrap(presentation.min()), accuracy: 1,
                           "Visible frames must stay still, not just their final layout: \(geometry.presentedFrames)")
        }

        try definitions.save([])
        try await cold.load()
        let emptyDeadline = ContinuousClock.now + .seconds(5)
        var empty = ""
        while ContinuousClock.now < emptyDeadline {
            await Task.yield()
            window.layoutIfNeeded()
            empty = try text(in: window)
            if empty.contains("playlist or Xtream") { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(empty.contains("playlist or Xtream"), "A confirmed empty catalog must still offer setup: \(empty)")
        XCTAssertFalse(empty.contains("Experimental"), empty)
    }

    private func text(in window: UIWindow) throws -> String {
        let image = DetailTransitionSnapshot.image(of: window)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private func foregroundScene() async throws -> UIWindowScene {
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        return try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
    }
}

@MainActor @Observable
private final class LiveTVLoadingGeometry {
    let chrome = NavigationChromeModel()
    var cacheReady = false
    var selection = NavigationRailDestination.home
    @ObservationIgnored var frames: [String: [CGRect]] = [:]
    @ObservationIgnored var presentedFrames: [String: [CGRect]] = [:]
    @ObservationIgnored var interaction: PlozzPinnedSidebarInteraction?
    @ObservationIgnored var navigationSuppressions: [Bool] = []
    @ObservationIgnored weak var guide: UICollectionView?

    func setNavigationSuppressed(_ suppressed: Bool) {
        if navigationSuppressions.last != suppressed { navigationSuppressions.append(suppressed) }
        chrome.setStackDepth(suppressed ? 1 : 0)
    }

    func record(_ value: [String: CGRect]) {
        for (phase, frame) in value where frame.width > 100 && frame.height > 20 {
            if frames[phase]?.last != frame { frames[phase, default: []].append(frame) }
        }
    }

    func recordPresentation(in window: UIWindow) {
        func visit(_ view: UIView) {
            if let list = view as? UICollectionView,
               list.collectionViewLayout is LiveTVGuideCollectionLayout {
                guide = list
            }
            if let marker = view as? LiveTVHeroLayoutView {
                let layer = marker.layer.presentation() ?? marker.layer
                let frame = layer.convert(layer.bounds, to: window.layer.presentation() ?? window.layer)
                if frame.width > 100, frame.height > 20, presentedFrames[marker.phase]?.last != frame {
                    presentedFrames[marker.phase, default: []].append(frame)
                }
            }
            view.subviews.forEach(visit)
        }
        visit(window)
    }
}

private struct LiveTVPinnedLoadingFixture<Content: View>: View {
    let pinned: Bool
    let geometry: LiveTVLoadingGeometry
    let content: Content

    var body: some View {
        @Bindable var geometry = geometry
        Group {
            if pinned {
                NavigationRailShell(
                    profile: Profile(id: "fixture", name: "Fixture"), entries: [],
                    destinations: [.home, .liveTV, .settings], selection: $geometry.selection,
                    onOpenProfileSwitcher: {}, chrome: geometry.chrome,
                    content: retainedContent, contentDestination: geometry.selection
                )
            } else {
                loadingContent
            }
        }
        .overlayPreferenceValue(LiveTVHeroBoundsKey.self) { anchors in
            GeometryReader { proxy in
                let origin = proxy.frame(in: .global).origin
                let frames = anchors.mapValues { proxy[$0].offsetBy(dx: origin.x, dy: origin.y) }
                Color.clear
                    .onChange(of: frames, initial: true) { _, frames in geometry.record(frames) }
                    .allowsHitTesting(false)
            }
        }
    }

    private var retainedContent: some View {
        let active = geometry.selection == .liveTV
        return ZStack {
            Color.clear
            RetainedLiveTVDestination(isActive: active) {
                loadingContent.background {
                    Color.clear.modifier(LiveTVHeroLayoutObservation(phase: "page"))
                }
            }
                .opacity(active ? 1 : 0)
                .disabled(!active)
        }
        .background { LiveTVLoadingInteractionCapture(geometry: geometry) }
    }

    @ViewBuilder private var loadingContent: some View {
        if geometry.cacheReady { content }
        else { LiveTVLoadingSkeleton() }
    }
}

private struct LiveTVLoadingInteractionCapture: View {
    let geometry: LiveTVLoadingGeometry
    @Environment(\.plozzPinnedSidebarInteraction) private var interaction

    var body: some View {
        Color.clear
            .onAppear { geometry.interaction = interaction }
    }
}

private final class InitialEmptySources: LiveTVSourcesStoring, @unchecked Sendable {
    func load() throws -> LiveTVSourcesConfiguration { .empty }
    func save(_ configuration: LiveTVSourcesConfiguration) throws {}
}

private final class InitialLibraryDefinitions: LibraryChannelDefinitionStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var definitions: [LibraryChannelDefinition] = []
    func load() throws -> [LibraryChannelDefinition] { lock.withLock { definitions } }
    func save(_ values: [LibraryChannelDefinition]) throws { lock.withLock { definitions = values } }
}

private struct InitialLibraryProvider: LibraryChannelCatalogProviding {
    let kind = ProviderKind.jellyfin
    let session = UserSession(
        server: MediaServer(id: "fixture", name: "Fixture", baseURL: URL(string: "https://fixture.invalid")!, provider: .jellyfin),
        userID: "fixture", userName: "Fixture", deviceID: "fixture", accessToken: "fixture"
    )
    func libraryChannelItems(in libraryID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        var item = MediaItem(id: "movie", title: "Fixture movie", kind: .movie, runtime: 3600)
        item.libraryID = libraryID
        return MediaPage(items: [item], startIndex: page.startIndex, totalCount: 1)
    }
    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage { throw AppError.notFound }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

@MainActor @Observable
private final class RetainedLiveTVMountState {
    var isActive = false
    var mounts = 0
}

private struct RetainedLiveTVMountFixture: View {
    let state: RetainedLiveTVMountState
    let preloads: Bool
    var waitForPreload: @MainActor () async throws -> Void = {}

    var body: some View {
        RetainedLiveTVDestination(isActive: state.isActive, preloads: preloads, waitForPreload: waitForPreload) {
            Color.black.onAppear { state.mounts += 1 }
        }
    }
}
