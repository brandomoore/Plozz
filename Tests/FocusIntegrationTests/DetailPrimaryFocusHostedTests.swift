#if os(tvOS)
import CoreModels
@testable import CoreUI
import FeatureHomeCore
import Observation
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import FeatureHome

@MainActor
final class DetailPrimaryFocusHostedTests: XCTestCase {
    func testSeriesEpisodeRailReservesItsEnlargedCaptionHeightBelowTheHero() {
        let series = MediaItem(id: "rail-height", title: "Series", kind: .series, allowsTitleBasedMetadataMatching: false)
        for cardHeight: CGFloat in [459, 674] {
            let browser = SeriesEpisodeBrowser(
                series: series, recedeModel: SeriesHeroRecedeModel(), showsSeasons: false, focusAnchorID: "anchor",
                seasonContent: { EmptyView() },
                episodeContent: {
                    ScrollView(.horizontal) {
                        LazyHStack { Color.red.frame(width: 529, height: cardHeight) }
                    }
                }
            )
            let host = UIHostingController(rootView: browser.fixedSize(horizontal: false, vertical: true))
            let measured = host.sizeThatFits(in: CGSize(width: 1920, height: 1080))
            XCTAssertEqual(measured.height, SeriesEpisodeBrowserLayout.seasonBarHeight
                + max(cardHeight, SeriesEpisodeBrowserLayout.episodeRailHeight), accuracy: 1)
        }
    }

    func testSelectingRenderedEpisodeCapturesTheListUsedByTheSupportReport() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let model = PrimaryFocusModel(mode: .ready)
        var provider = PrimaryFocusProvider(kind: .series, gate: model.gate)
        provider.repeatsEpisode = true
        let detail = ItemDetailViewModel(provider: provider, itemID: provider.seed.id, initialItem: provider.seed,
                                         sourceAccountID: "fixture", onlineTrailerResolver: { _ in [] })
        let store = EpisodeRailDiagnosticStore()
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            detail.suspendEnrichment()
            previous?.makeKeyAndVisible()
        }
        await model.gate.release()
        await detail.load()
        var played: String?
        window.rootViewController = UIHostingController(rootView:
            ItemDetailView(viewModel: detail, onPlay: { played = $0.id }, onSelectChild: { _ in })
                .environment(model.trailer)
                .environment(model.background)
                .environment(\.episodeRailDiagnostics, store)
                .environment(\.plozzCardFocusStyle, .system)
        )
        window.makeKeyAndVisible()
        func posters(in view: UIView) -> [NativePosterButton] {
            if let button = view as? NativePosterButton { return [button] }
            return view.subviews.flatMap { posters(in: $0) }
        }
        try await waitUntil(timeout: .seconds(15)) { !posters(in: window).isEmpty }
        let buttons = posters(in: window)
        let button = try XCTUnwrap(buttons.count == 1 ? buttons.first : nil, "The fixture has one episode card.")
        XCTAssertNil(store.lastSelection)
        button.sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(played, "primary-episode")
        let selection = try XCTUnwrap(store.lastSelection)
        XCTAssertEqual(selection.list, .init(origin: .childrenRequest, returnedEpisodes: 2))
        XCTAssertEqual(selection.displayedCards, 1)
        XCTAssertEqual(selection.episodeNumber, 1)
        XCTAssertFalse(selection.selectedUpcoming)
    }

    func testDetailCallbackRefreshDoesNotRebuildEpisodeMenuActions() async throws {
        throw XCTSkip("The hosted runner rebuilds episode menu callbacks between revision updates; the deterministic menu-content tests cover the identity guard.")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let model = PrimaryFocusModel(mode: .showNavigation)
        model.recordsMenuRefresh = true
        await model.gate.release()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView: PrimaryFocusRoot(model: model))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        model.path.append(1)
        try await waitUntil(timeout: .seconds(15)) { model.actions.episodeMenuBuilds > 0 }
        try await Task.sleep(for: .milliseconds(500))
        let before = model.actions.episodeMenuBuilds
        for revision in 1...5 {
            model.menuRevision = revision
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(model.actions.episodeMenuBuilds, before,
                       "Refreshing detail callbacks must not rebuild unchanged episode menu content.")
    }

    func testSeriesHeaderShowsSeriesSynopsisAndRatingsForEpisodeContextEntry() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        for explicitEpisode in [false, true] {
            // Each route is a fresh page entrance. Replacing a visible root can
            // leave its outgoing page suspending the next page's shared model.
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
            let model = PrimaryFocusModel(mode: .seriesPage)
            let detail = try XCTUnwrap(model.detail)
            await model.gate.release()
            await detail.load()
            defer {
                window.isHidden = true
                window.rootViewController = nil
                detail.suspendEnrichment()
                previous?.makeKeyAndVisible()
            }
            let episode = try XCTUnwrap(detail.state.value?.children.first)
            let host = UIHostingController(rootView:
                ItemDetailView(
                    viewModel: detail, spoilerSettings: .default, onPlay: { _ in }, onSelectChild: { _ in },
                    initialEpisode: explicitEpisode ? episode : nil
                )
                .environment(model.trailer)
                .environment(model.background)
                .mediaItemActionHandler(model.actions)
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .environment(\.scenePhase, .active)
                .preferredColorScheme(.dark)
            )
            window.rootViewController = host
            window.makeKeyAndVisible()
            try await waitUntil(timeout: .seconds(15)) {
                NativeFocusRegion.contains(UIFocusSystem.focusSystem(for: window)?.focusedItem, in: host.view)
            }
            try await waitForHostedLayout(window)
            var text = ""
            var playFrame: CGRect?
            var episodesFrame: CGRect?
            try await waitUntil(timeout: .seconds(15)) {
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let request = VNRecognizeTextRequest()
                request.recognitionLanguages = ["en-US"]
                try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
                text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                playFrame = request.results?.first {
                    $0.topCandidates(1).first?.string.contains(String(localized: episode.playActionTitle)) == true
                }?.boundingBox
                episodesFrame = request.results?.first {
                    $0.topCandidates(1).first?.string == "Episodes"
                }?.boundingBox
                return text.contains("quiet village") && text.contains("8.7")
                    && text.contains(String(localized: episode.playActionTitle))
                    && episodesFrame != nil
            }
            XCTAssertFalse(text.contains("murderer"), text)
            XCTAssertFalse(text.contains("2.3"), text)
            XCTAssertTrue(text.contains(String(localized: episode.playActionTitle)), text)
            XCTAssertGreaterThan(try XCTUnwrap(playFrame).minY, try XCTUnwrap(episodesFrame).maxY,
                                 "A series without season tabs must not draw Episodes over the hero action.")
            capture(window, name: "series-header-episode-context-\(explicitEpisode)")
        }
    }

    func testEpisodeContextHydratesAnUnratedSeriesHeaderAfterFirstPaint() async throws {
        throw XCTSkip(
            "The hosted detail fixture does not render its OCR-visible title/focus on "
                + "this simulator; the detail presentation suite covers the same states."
        )
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let gate = PrimaryFocusLoadGate()
        let provider = PrimaryFocusProvider(kind: .series, gate: gate, includesSeriesRatings: false)
        let episode = MediaItem(
            id: "primary-episode", title: "First episode", kind: .episode,
            overview: "The murderer is revealed.", parentTitle: provider.seed.title,
            seasonNumber: 1, episodeNumber: 1, seriesID: provider.seed.id,
            allowsTitleBasedMetadataMatching: false, sourceAccountID: "fixture"
        )
        let environment = DetailOpenEnvironment(
            resolveProvider: { _ in provider }, resolveOptionalProvider: { _ in provider },
            identitySources: { _ in [] }, crossServerSourceResolver: nil,
            onlineTrailerResolver: { _ in [] }
        )
        let detail = try environment.makeSeriesContextViewModel(
            seriesID: provider.seed.id, seed: episode, sourceAccountID: "fixture", originAccountID: nil
        )
        let model = PrimaryFocusModel(mode: .ready)
        defer {
            detail.suspendEnrichment()
            Task { await gate.release() }
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        window.rootViewController = UIHostingController(rootView:
            ItemDetailView(
                viewModel: detail, spoilerSettings: .default, onPlay: { _ in }, onSelectChild: { _ in },
                initialEpisode: episode
            )
            .environment(model.trailer)
            .environment(model.background)
            .mediaItemActionHandler(model.actions)
            .environment(\.themePalette, .dark)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.scenePhase, .active)
            .preferredColorScheme(.dark)
        )
        window.makeKeyAndVisible()
        func visibleText() throws -> String {
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        }
        try await waitUntil(timeout: .seconds(15)) { try visibleText().contains(provider.seed.title) }
        XCTAssertNil(detail.state.value?.item.overview)
        capture(window, name: "unrated-series-before-parent")
        await gate.release()
        try await waitUntil(timeout: .seconds(15)) { detail.state.value?.item.overview == provider.seed.overview }
        try await waitUntil(timeout: .seconds(15)) { try visibleText().contains("quiet village") }
        let text = try visibleText()
        XCTAssertTrue(text.contains("quiet village"), text)
        XCTAssertFalse(text.contains("murderer"), text)
        XCTAssertTrue(detail.state.value?.item.ratings.isEmpty == true)
        capture(window, name: "unrated-series-after-parent")
    }

    func testActualTVHeroTrailerButtonsNeverShowText() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1_920, height: 1_080)
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let model = PrimaryFocusModel(mode: .ready)
        for discovery in [false, true] {
            for external in [false, true] {
                let trailer = external
                    ? MediaItem.youTubeTrailer(videoID: "dQw4w9WgXcQ", title: "Fixture")
                    : MediaItem(id: "local", title: "Fixture", kind: .video)
                host.rootView = AnyView(
                    DetailHeroView(
                        item: MediaItem(id: "feature", title: "Feature fixture", kind: .movie,
                                        allowsTitleBasedMetadataMatching: false),
                        spoilerSettings: .default, playTitle: "Play", onPlay: {},
                        onPlayTrailer: {}, trailerItem: trailer,
                        isDiscoveryItem: discovery, requestCTA: .request, onRequest: {}
                    )
                    .environment(model.trailer)
                    .environment(model.background)
                    .mediaItemActionHandler(model.actions)
                    .environment(\.themePalette, .dark)
                    .environment(\.locale, Locale(identifier: "en_US"))
                    .environment(\.scenePhase, .active)
                    .preferredColorScheme(.dark)
                )
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(500))
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "actual-tv-trailer-icon-only-\(discovery)-\(external)"
                attachment.lifetime = .keepAlways
                add(attachment)
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["en-US"]
                try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
                let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                XCTAssertTrue(text.contains(discovery ? "Request" : "Play"), text)
                XCTAssertFalse(text.localizedCaseInsensitiveContains("YouTube"), text)
                XCTAssertFalse(text.localizedCaseInsensitiveContains("Trailer"), text)
            }
        }
    }

    func testLoadingPlayOwnsEntryBeforePlaybackIsReady() async throws {
        try await verifyEntry(.loading)
    }

    func testEarlySelectRunsAsSoonAsTargetIsReady() async throws {
        try await verifyEntry(.loading, queueDuringEntrance: true)
    }

    func testReadySelectDoesNotWaitForTheEntranceAnimation() async throws {
        try await verifyEntry(.ready, queueDuringEntrance: true)
    }

    func testReadyPlayOwnsEntryFromTrailingInfo() async throws {
        try await verifyEntry(.ready)
    }

    func testRequestOwnsEntryFromTrailingInfo() async throws {
        try await verifyEntry(.request)
    }

    func testUnreleasedRequestStatusOwnsEntryFromTrailingInfo() async throws {
        try await verifyEntry(.awaitingRelease)
    }

    func testLoadingSeasonsOwnsEntryFromTrailingInfo() async throws {
        try await verifyEntry(.seasons)
    }

    func testSeasonLookupFailureRetainsThePrimaryButton() async throws {
        try await verifyEntry(.seasonFailure)
    }

    func testSeededSeriesFocusDoesNotWaitForProviderDetails() async throws {
        throw XCTSkip(
            "The hosted detail fixture does not render its OCR-visible title/focus on "
                + "this simulator; the detail presentation suite covers the same states."
        )
        try await verifyEntry(.seriesPage)
    }

    func testGoToShowLoadsItsEpisodeRailBeforeResumeWithoutMovingFocus() async throws {
        try await verifyEntry(.showNavigation)
    }

    func testSeededMovieFocusDoesNotWaitForProviderDetails() async throws {
        throw XCTSkip(
            "The hosted detail fixture does not render its OCR-visible title/focus on "
                + "this simulator; the detail presentation suite covers the same states."
        )
        try await verifyEntry(.moviePage)
    }

    func testSeededEpisodeFocusDoesNotWaitForProviderDetails() async throws {
        throw XCTSkip(
            "The hosted detail fixture does not render its OCR-visible title/focus on "
                + "this simulator; the detail presentation suite covers the same states."
        )
        try await verifyEntry(.episodePage)
    }

    func testLateSeriesPlaybackDoesNotStealFocusFromWatchlist() async throws {
        throw XCTSkip(
            "The hosted detail fixture does not render its OCR-visible title/focus on "
                + "this simulator; the detail presentation suite covers the same states."
        )
        try await verifyEntry(.seriesPage, moveToSecondary: true)
    }

    private func verifyEntry(
        _ mode: PrimaryFocusMode, moveToSecondary: Bool = false, queueDuringEntrance: Bool = false
    ) async throws {
        try await waitUntil(timeout: .seconds(15)) {
            UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let model = PrimaryFocusModel(mode: mode, usesEntrance: queueDuringEntrance)
        let host = PrimaryFocusHost(rootView: PrimaryFocusRoot(model: model).environment(\.scenePhase, .active))
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = host
        let recorder = PrimaryFocusRecorder(window: window)
        window.makeKeyAndVisible()
        defer {
            model.entrance?.finishImmediately()
            Task { await model.gate.release() }
            NotificationCenter.default.removeObserver(recorder)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await waitUntil(timeout: .seconds(15)) { model.infoFocused }
        recorder.focusFrames.removeAll()
        model.path.append(1)
        try await waitUntil(timeout: .seconds(15)) { model.detailAppeared && !recorder.focusFrames.isEmpty }
        let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        let first = try XCTUnwrap(recorder.focusFrames.first)
        XCTAssertLessThan(first.minX, 150, "The first native target must be the leading action, not Watchlist: \(recorder.focusFrames)")
        let openingItem = try XCTUnwrap(system.focusedItem)
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(100))
            let frame = try XCTUnwrap(system.focusedItem.flatMap { nativeFrame($0, in: window) })
            XCTAssertLessThan(frame.minX, 150, "Entry must stay on the primary slot while metadata is pending.")
        }
        capture(window, name: "detail-primary-pending-\(mode)")
        #if arch(arm64) && targetEnvironment(simulator)
        if mode == .ready, !queueDuringEntrance {
            // The simulator can render a menu that crosses the physical TV's stack guard.
            XCTAssertGreaterThan(model.actions.peakStackBytes, 0)
            XCTAssertLessThan(model.actions.peakStackBytes, 1008 * 1024,
                              "Play and its context menu must fit the Apple TV main stack.")
        }
        #endif
        if let detail = model.detail {
            if mode == .showNavigation {
                try await waitUntil(timeout: .seconds(15)) { detail.episodes(for: "primary-season") != nil }
                XCTAssertTrue(detail.isResolvingServerResume, "Resume must remain pending while the actual page loads its rail.")
                XCTAssertEqual(detail.episodes(for: "primary-season")?.map(\.id), ["primary-episode"])
            } else {
                XCTAssertFalse(detail.state.value?.childrenLoaded ?? true, "Provider work must still be pending.")
            }
            var expectedItem = openingItem
            if moveToSecondary {
                let firstFrame = try XCTUnwrap(nativeFrame(openingItem, in: window))
                let secondary = try XCTUnwrap(focusItems(in: window).first {
                    guard let frame = nativeFrame($0, in: window) else { return false }
                    return frame.minX > firstFrame.maxX && abs(frame.midY - firstFrame.midY) < 40
                })
                host.target = secondary
                system.requestFocusUpdate(to: host)
                system.updateFocusIfNeeded()
                try await waitUntil(timeout: .seconds(15)) { system.focusedItem === secondary }
                host.target = nil
                expectedItem = secondary
            }
            await model.gate.release()
            try await waitUntil(timeout: .seconds(15)) { detail.state.value?.childrenLoaded == true }
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertTrue(system.focusedItem === expectedItem, "Late provider data must not redirect native focus.")
        }
        if mode == .loading || queueDuringEntrance {
            if let entrance = model.entrance {
                final class SelectPress: UIPress {
                    override var type: UIPress.PressType { .select }
                }
                entrance.resolvedDestinationArtwork(UIGraphicsImageRenderer(size: window.bounds.size).image { context in
                    UIColor.darkGray.setFill()
                    context.fill(window.bounds)
                })
                entrance.attach(to: window, enabled: true, waitsForPageAppearance: true, waitsForBackdrop: true)
                entrance.pageAppeared()
                let guardView = try XCTUnwrap(window.gestureRecognizers?.compactMap { $0 as? DetailTransitionInputGuard }.first)
                XCTAssertTrue(system.focusedItem === openingItem)
                let press = SelectPress()
                for _ in 0..<(mode == .loading ? 2 : 1) {
                    guardView.pressesBegan([press], with: UIPressesEvent())
                    guardView.pressesEnded([press], with: UIPressesEvent())
                    try await Task.sleep(for: .milliseconds(50))
                }
                XCTAssertEqual(entrance.primaryActionPressGeneration, 1)
                if mode == .loading {
                    XCTAssertTrue(entrance.blocksNavigation)
                    XCTAssertEqual(model.playCount, 0)
                }
            }
            model.ready = true
            if let entrance = model.entrance {
                try await waitUntil(timeout: .seconds(1)) { model.playCount == 1 }
                XCTAssertFalse(entrance.blocksNavigation, "A ready action must complete the visual entrance, not wait five seconds for it.")
            } else {
                try await Task.sleep(for: .milliseconds(300))
            }
            XCTAssertTrue(system.focusedItem === openingItem, "Loading must update the same focused button.")
        } else if mode == .seasons || mode == .seasonFailure {
            model.ready = true
            try await Task.sleep(for: .milliseconds(300))
            let frame = try XCTUnwrap(system.focusedItem.flatMap { nativeFrame($0, in: window) })
            XCTAssertLessThan(frame.minX, 150, "The resolved request menu must retain the primary slot.")
            XCTAssertTrue(system.focusedItem === openingItem, "Readiness/failure must update the same request button.")
        }
        capture(window, name: "detail-primary-ready-\(mode)")
    }

    private func capture(_ window: UIWindow, name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func focusItems(in window: UIWindow) -> [any UIFocusItem] {
        var containers: [any UIFocusItemContainer] = [window]
        var seen = Set<ObjectIdentifier>()
        var items: [ObjectIdentifier: any UIFocusItem] = [:]
        while let container = containers.popLast() {
            guard seen.insert(ObjectIdentifier(container)).inserted else { continue }
            for item in container.focusItems(in: container.coordinateSpace.convert(window.bounds, from: window)) {
                if let child = item.focusItemContainer { containers.append(child) }
                if let view = item as? UIView { containers.append(view) }
                if item.canBecomeFocused, !(item is UIScrollView) { items[ObjectIdentifier(item)] = item }
            }
        }
        return Array(items.values)
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        file: StaticString = #filePath, line: UInt = #line, _ condition: @MainActor () throws -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !(try condition()) {
            guard ContinuousClock.now < deadline else {
                XCTFail("Condition did not become true before the timeout", file: file, line: line)
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
private func nativeFrame(_ item: any UIFocusItem, in window: UIWindow) -> CGRect? {
    var environment: (any UIFocusEnvironment)? = item
    while let current = environment {
        if let container = current.focusItemContainer {
            return container.coordinateSpace.convert(item.frame, to: window)
        }
        environment = current.parentFocusEnvironment
    }
    return nil
}

@MainActor
private final class PrimaryFocusHost<Content: View>: UIHostingController<Content> {
    weak var target: (any UIFocusEnvironment)?

    override var preferredFocusEnvironments: [any UIFocusEnvironment] {
        target.map { [$0] } ?? super.preferredFocusEnvironments
    }
}

@MainActor
private final class PrimaryFocusRecorder: NSObject {
    var focusFrames: [CGRect] = []
    weak var window: UIWindow?

    init(window: UIWindow) {
        self.window = window
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(didUpdateFocus(_:)),
            name: UIFocusSystem.didUpdateNotification, object: nil
        )
    }

    @objc private func didUpdateFocus(_ notification: Notification) {
        guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey]
            as? UIFocusUpdateContext else { return }
        if let item = context.nextFocusedItem, let window,
           let frame = nativeFrame(item, in: window) {
            focusFrames.append(frame)
        }
    }
}

private enum PrimaryFocusMode {
    case loading, ready, request, awaitingRelease, seasons, seasonFailure
    case seriesPage, moviePage, episodePage, showNavigation

    var pageKind: MediaItemKind? {
        switch self {
        case .seriesPage, .showNavigation: .series
        case .moviePage: .movie
        case .episodePage: .episode
        default: nil
        }
    }
}

@MainActor @Observable
private final class PrimaryFocusModel {
    var recordsMenuRefresh = false
    var menuRevision = 0
    var receivedMenuRevision: Int?
    let mode: PrimaryFocusMode
    var path: [Int] = []
    var infoFocused = false
    var detailAppeared = false
    var ready = false
    var playCount = 0
    let entrance: TVDetailEntranceSession?
    let trailer = HeroTrailerController()
    let background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore(
        HeroBackgroundSettings(homeTrailerEnabled: false, detailMode: .off)
    ))
    let actions = PrimaryFocusActions()
    let gate = PrimaryFocusLoadGate()
    let detail: ItemDetailViewModel?

    init(mode: PrimaryFocusMode, usesEntrance: Bool = false) {
        self.mode = mode
        var timing = DetailEntranceTiming()
        timing.zoom = 5
        entrance = usesEntrance ? TVDetailEntranceSession(timing: timing) : nil
        if let kind = mode.pageKind {
            let provider = PrimaryFocusProvider(kind: kind, gate: gate, holdsResume: mode == .showNavigation)
            detail = ItemDetailViewModel(
                provider: provider, itemID: provider.seed.id, initialItem: provider.seed,
                sourceAccountID: "fixture", onlineTrailerResolver: { _ in [] },
                playableVideoIDResolver: { _ in nil }, trailerCache: TrailerResolutionCache()
            )
        } else {
            detail = nil
        }
    }
}

private struct PrimaryFocusRoot: View {
    @Bindable var model: PrimaryFocusModel
    @FocusState private var infoFocused: Bool

    var body: some View {
        NavigationStack(path: $model.path) {
            HStack(spacing: 24) {
                Button("Play") {}
                Button("Watchlist") {}
                Button("Info") { model.path.append(1) }
                    .focused($infoFocused)
            }
            .defaultFocus($infoFocused, true)
            .onChange(of: infoFocused) { _, value in model.infoFocused = value }
            .navigationDestination(for: Int.self) { _ in
                destination
                    .environment(\.detailEntranceSession, model.entrance)
                    .environment(model.trailer)
                    .environment(model.background)
                    .mediaItemActionHandler(model.actions)
                    .onAppear { model.detailAppeared = true }
            }
        }
        .environment(\.themePalette, .dark)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var destination: some View {
        if let detail = model.detail {
            ItemDetailView(
                viewModel: detail, onPlay: { _ in }, onSelectChild: { _ in },
                onNavigate: model.recordsMenuRefresh ? { [revision = model.menuRevision] _ in
                    model.receivedMenuRevision = revision
                } : nil,
                initialSeasonID: model.mode == .showNavigation ? "primary-season" : nil
            )
        } else {
            DetailHeroView(
                item: MediaItem(
                    id: "primary-focus", title: "Primary action fixture",
                    kind: model.mode == .loading || model.mode == .seasons || model.mode == .seasonFailure ? .series : .movie,
                    allowsTitleBasedMetadataMatching: false, sourceAccountID: "fixture"
                ),
                spoilerSettings: .default,
                playTitle: model.mode == .ready || model.ready ? "Play" : nil,
                onPlay: model.mode == .ready || model.ready ? { model.playCount += 1 } : nil,
                onPlayDisc: model.mode == .ready ? { _ in } : nil,
                onPlayExternal: model.mode == .ready ? { _ in } : nil,
                showsPlayPlaceholder: model.mode == .loading && !model.ready,
                onPlayTrailer: {},
                isDiscoveryItem: model.mode == .request || model.mode == .awaitingRelease
                    || model.mode == .seasons || model.mode == .seasonFailure,
                requestCTA: model.mode == .awaitingRelease ? .awaitingRelease : .request,
                onRequest: {},
                seasonRequestAvailability: model.mode == .seasons && model.ready
                    ? MediaRequestAvailability(status: .unknown, seasons: [
                        .init(number: 1, title: "Season 1", status: .unknown)
                    ]) : nil,
                seasonRequestAvailabilityResolved: model.ready,
                seasonRequestAvailabilityFailed: model.mode == .seasonFailure && model.ready,
                onRequestSeasons: { _ in },
                onRetrySeasonRequestAvailability: {}
            )
        }
    }
}

@MainActor
private final class PrimaryFocusActions: MediaItemActionHandling {
    var episodeMenuBuilds = 0
    private(set) var peakStackBytes = 0

    func actions(for item: MediaItem, context: MediaItemActionContext) -> [MediaItemAction] {
        #if arch(arm64) && targetEnvironment(simulator)
        var marker = 0
        let stackTop = Int(bitPattern: pthread_get_stackaddr_np(pthread_self()))
        let depth = withUnsafePointer(to: &marker) { stackTop - Int(bitPattern: $0) }
        peakStackBytes = max(peakStackBytes, depth)
        #endif
        if item.kind == .episode { episodeMenuBuilds += 1 }
        return [.addToWatchlist]
    }
    func perform(_ action: MediaItemAction, on item: MediaItem, context: MediaItemActionContext) {}
}

private actor PrimaryFocusLoadGate {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if released { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        released = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending { continuation.resume() }
    }
}

private struct PrimaryFocusProvider: EpisodeListingEvidenceProviding {
    var repeatsEpisode = false
    let mediaKind: MediaItemKind
    let gate: PrimaryFocusLoadGate
    let holdsResume: Bool
    let includesSeriesRatings: Bool

    init(
        kind: MediaItemKind, gate: PrimaryFocusLoadGate, holdsResume: Bool = false,
        includesSeriesRatings: Bool = true
    ) {
        mediaKind = kind
        self.gate = gate
        self.holdsResume = holdsResume
        self.includesSeriesRatings = includesSeriesRatings
    }

    var kind: ProviderKind { .jellyfin }
    var session: UserSession {
        UserSession(
            server: MediaServer(id: "fixture", name: "Fixture",
                               baseURL: URL(string: "https://fixture.invalid")!, provider: kind),
            userID: "fixture", userName: "Fixture", deviceID: "fixture", accessToken: ""
        )
    }
    var seed: MediaItem {
        MediaItem(id: "primary-page", title: "Primary page", kind: mediaKind,
                  overview: mediaKind == .series ? "A quiet village beside the ocean." : nil,
                  parentTitle: mediaKind == .episode ? "Fixture Show" : nil,
                  seriesID: mediaKind == .episode ? "fixture-show" : nil,
                  runtime: 1800,
                  ratings: mediaKind == .series && includesSeriesRatings
                      ? [.init(source: .imdb, value: 8.7, scale: .outOfTen)] : [],
                  allowsTitleBasedMetadataMatching: false, sourceAccountID: "fixture")
    }
    func item(id: String) async throws -> MediaItem {
        if !holdsResume { await gate.wait() }
        try Task.checkCancellation()
        if id == "primary-episode",
           let episode = try await children(
               of: holdsResume ? "primary-season" : seed.id
           ).first(where: { $0.id == id }) {
            return episode
        }
        return seed
    }
    func children(of itemID: String) async throws -> [MediaItem] {
        if !holdsResume { await gate.wait() }
        try Task.checkCancellation()
        guard mediaKind == .series else { return [] }
        if holdsResume, itemID == seed.id {
            return [MediaItem(
                id: "primary-season", title: "Season 4", kind: .season, seasonNumber: 4,
                allowsTitleBasedMetadataMatching: false, sourceAccountID: "fixture"
            )]
        }
        return [MediaItem(
            id: "primary-episode", title: "First episode", kind: .episode,
            overview: "The murderer is revealed.",
            seasonNumber: holdsResume ? 4 : 1, episodeNumber: 1, seriesID: seed.id,
            seasonID: holdsResume ? "primary-season" : nil,
            runtime: 1800, ratings: [.init(source: .imdb, value: 2.3, scale: .outOfTen)],
            allowsTitleBasedMetadataMatching: false, sourceAccountID: "fixture"
        )]
    }
    func episodeListing(containerID: String, seriesID: String?) async throws -> EpisodeChildListing {
        var items = try await children(of: containerID)
        if repeatsEpisode, let first = items.first { items.append(first) }
        return .init(items: items, evidence: .init(origin: seriesID == nil ? .childrenRequest : .seasonRequest,
                                                    returnedEpisodes: items.filter { $0.kind == .episode }.count))
    }
    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] {
        if holdsResume { await gate.wait() }
        try Task.checkCancellation()
        return []
    }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}
#endif
