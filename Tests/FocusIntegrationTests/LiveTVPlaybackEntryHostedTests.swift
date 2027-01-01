import AVFoundation
import CoreModels
import CoreUI
import EnginePlozzigen
import FeatureLiveTVCore
import Observation
import SwiftUI
import UIKit
import XCTest
@testable import FeatureLiveTV
@testable import FeaturePlayback
@testable import ProviderIPTV

@MainActor
final class LiveTVPlaybackEntryHostedTests: XCTestCase {
    func testPlayingBehindGuideChannelKeepsItsItemAndMotionWithDefaultRewind() async throws {
        try await checkPlayingBehindGuideChannel(settings: .default)
    }

    func testPlayingBehindGuideMasterPlaylistKeepsItsItemAndMotionWithDefaultRewind() async throws {
        try await checkPlayingBehindGuideChannel(settings: .default, renditionDelay: .milliseconds(80))
    }

    func testPlayingBehindGuideSoftwareChannelKeepsItsDecoderAndMotionAcrossSelectAndBack() async throws {
        try await checkPlayingBehindGuideChannel(settings: .default, raw: true)
    }

    func testPlayingBehindGuideChannelKeepsItsItemAndMotionWithRewindOff() async throws {
        var settings = PlaybackSettings.default
        settings.localLiveRewind = false
        try await checkPlayingBehindGuideChannel(settings: settings)
    }

    private func checkPlayingBehindGuideChannel(settings: PlaybackSettings, raw: Bool = false,
                                                renditionDelay: Duration? = nil) async throws {
        let source = try RollingIPTVSource(bundle: Bundle(for: Self.self), fragmented: false, fault: .none,
                                           raw: raw, renditionDelay: renditionDelay)
        let server = try IPTVTestHTTPServer { source.response(to: $0) }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        source.setBase(base)
        let relay = try IPTVPlaybackProxy(origin: base.appendingPathComponent(raw ? "raw.ts" : "entry.m3u8"),
                                          headers: ["X-Fixture-Account": "private"])
        addTeardownBlock { await relay.stop() }
        let stream = try await relay.start()

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let probe = PlaybackEntryProbe()
        probe.active = true
        probe.phase = .active
        probe.settingsStore = try guideSettings()
        let group = LiveChannelOutputGroup()
        var decoder: PlozzigenVideoEngine?
        var creations = 0
        let host = UIHostingController(rootView: PlaybackEntryFixture(probe: probe, loader: .init(stream: stream)) { input in
            AnyView(LiveChannelPlayerView(
                channelID: input.channel.id, title: input.channel.name, input: input.input, logoURL: nil,
                makeEngine: {
                    let engine = try PlozzigenVideoEngine(liveBufferPreference: { .automatic })
                    decoder = engine
                    creations += 1
                    return LibraryLiveChannelEngine(engine: engine)
                }, onPreviousChannel: input.previousChannel, onNextChannel: input.nextChannel,
                isFavorite: false, canToggleFavorite: false, onToggleFavorite: {},
                isExpanded: input.isExpanded, usesNativeFullscreen: true, isActive: input.isPlaybackActive,
                onReturnToGuide: input.returnToGuide, onPlaybackStarted: input.playbackStarted,
                reportingID: input.reportingID, onPlaybackUpdate: input.playbackUpdate,
                onPlaybackFailed: input.playbackFailed, onPresentedFrameChange: { shown in
                    input.presentedFrameChanged(shown)
                    probe.playingID = shown ? input.reportingID : nil
                }, outputGroup: group, outputID: input.paneID,
                isAudible: false, countsAsWatching: input.countsAsWatching, displayTransitionSettings: { settings },
                isAuthorized: input.isAuthorized))
        })
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let deadline = ContinuousClock.now + .seconds(30)
        // Focus never starts a picture. Establish a playing guide via Watch and Back first.
        try await probe.watchFixture(until: deadline)
        while (probe.input?.isExpanded != true || host.presentedViewController == nil || probe.playingID == nil),
              ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        let firstWatch = try XCTUnwrap(probe.input)
        XCTAssertTrue(firstWatch.isExpanded)
        firstWatch.returnToGuide()
        while (probe.input?.isExpanded != false || host.presentedViewController != nil),
              ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertNil(host.presentedViewController)
        XCTAssertEqual(probe.input?.reportingID, firstWatch.reportingID)
        let preview = try XCTUnwrap(probe.input)
        XCTAssertEqual(probe.playingID, preview.reportingID)
        XCTAssertFalse(preview.isExpanded)
        let engine = try XCTUnwrap(decoder)
        let generation = try XCTUnwrap(engine.activePictureSourceID)
        let item = engine.nowPlayingPlayer?.currentItem
        if raw { XCTAssertEqual(engine.liveSnapshot.route, .software) } else { XCTAssertNotNil(item) }
        let output = try HostedPlaybackFrameProbe(view: engine.makeVideoOutputView())
        defer { output.close() }
        while (engine.liveSnapshot.phase != .playing || (raw && engine.liveSnapshot.position < 4)
               || output.fingerprint() == nil),
              ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(engine.liveSnapshot.phase, .playing)
        var lastFrame = ContinuousClock.now
        var previousImage: UInt64?
        func showsSpinner(_ view: UIView) -> Bool {
            guard !view.isHidden, view.alpha > 0 else { return false }
            if let activity = view as? UIActivityIndicatorView, activity.isAnimating { return true }
            return view.subviews.contains { showsSpinner($0) }
        }
        func sample(for duration: Duration, fullscreen: Bool) async throws -> (frames: Int, gap: Duration, pollGap: Duration) {
            let start = ContinuousClock.now
            var lastPoll = start, pollGap = Duration.zero
            var gap = Duration.zero, frames = 0, loading = false
            while ContinuousClock.now < start + duration {
                let poll = ContinuousClock.now
                pollGap = max(pollGap, lastPoll.duration(to: poll))
                lastPoll = poll
                if let image = output.fingerprint(), image != previousImage {
                    previousImage = image
                    let now = ContinuousClock.now
                    gap = max(gap, lastFrame.duration(to: now))
                    lastFrame = now
                    frames += 1
                }
                loading = loading || engine.liveSnapshot.phase != .playing
                    || (fullscreen && host.presentedViewController?.viewIfLoaded.map(showsSpinner) == true)
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(loading, "Unexpected playback activity \(fullscreen ? "after Select" : "before Select").")
            return (frames, max(gap, lastFrame.duration(to: .now)), max(pollGap, lastPoll.duration(to: .now)))
        }
        let before = try await sample(for: .seconds(2), fullscreen: false)
        XCTAssertGreaterThan(before.frames, 10)
        preview.tuneChannel(preview.channel.id)
        let after = try await sample(for: .seconds(2), fullscreen: true)
        XCTAssertTrue(probe.input?.isExpanded == true)
        XCTAssertNotNil(host.presentedViewController)
        XCTAssertEqual(probe.input?.reportingID, preview.reportingID)
        XCTAssertTrue(engine.nowPlayingPlayer?.currentItem === item, "Select must not replace the playing item.")
        XCTAssertEqual(creations, 1)
        XCTAssertEqual(source.counts.opens, 1)
        if renditionDelay != nil { XCTAssertEqual(source.renditionReadsAtFirstMedia, 1) }
        XCTAssertGreaterThan(after.frames, 10)
        print("GUIDE_SELECT preview_gap=\(before.gap) fullscreen_gap=\(after.gap) frames=\(after.frames) poll_gap=\(after.pollGap)")
        XCTAssertLessThan(after.gap, min(.milliseconds(300), before.gap + .milliseconds(150)))
        let watching = try XCTUnwrap(probe.input)
        watching.returnToGuide()
        let back = try await sample(for: .seconds(2), fullscreen: false)
        let returned = ContinuousClock.now + .seconds(5)
        while (probe.playingID != preview.reportingID || probe.input?.isExpanded != false),
              ContinuousClock.now < returned { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(probe.playingID, preview.reportingID)
        XCTAssertEqual(probe.input?.isExpanded, false)
        XCTAssertGreaterThan(back.frames, 10)
        XCTAssertLessThan(back.gap, min(.milliseconds(300), before.gap + .milliseconds(150)))
        XCTAssertEqual(engine.activePictureSourceID, generation, "Neither Select nor Back may replace the decoder.")
        XCTAssertEqual(source.counts.opens, 1)
        XCTAssertTrue(engine.nowPlayingPlayer?.currentItem === item)
        // Back hides the software feeder cushion, not the HLS origin's sliding window.
        if raw {
            XCTAssertEqual(engine.liveSnapshot.route, .software)
            XCTAssertNil(engine.liveSnapshot.seekableRange)
        } else {
            XCTAssertEqual(engine.liveSnapshot.route, .nativeHLS)
            let ranges = try XCTUnwrap(item).seekableTimeRanges.map { $0.timeRangeValue }
            let window = try XCTUnwrap(LiveSeekableWindow(ranges: ranges.map {
                (start: $0.start.seconds, duration: $0.duration.seconds)
            }))
            XCTAssertEqual(engine.liveSnapshot.seekableRange, window.lowerBound...window.upperBound)
        }
    }

    func testPlayingSDRPromotionRespectsFrameRateFadePreference() {
        let transition = LiveChannelDisplayTransition()
        defer { transition.reset() }
        var settings = PlaybackSettings.default
        settings.fadeOnFrameRateChange = false
        let token = transition.beginPlayback(isFullscreen: true, changesSource: false, range: .sdr, settings: settings)
        XCTAssertTrue(transition.preparePlaybackImmediatelyIfUnveiled(token))
        transition.update(range: .sdr, hasPresentedFrame: true, failed: false)
        XCTAssertFalse(transition.hidesControls)
        XCTAssertNil(LiveChannelDisplayTransition.exitKind(range: .sdr, settings: settings))
        settings.fadeOnFrameRateChange = true
        _ = transition.beginPlayback(isFullscreen: true, changesSource: false, range: .sdr, settings: settings)
        XCTAssertTrue(transition.hidesControls)
        XCTAssertEqual(LiveChannelDisplayTransition.exitKind(range: .sdr, settings: settings), .frameRate)
        settings.fadeOnFrameRateChange = false
        for range in [SourceDynamicRange.hdr10, .hlg, .dolbyVision] {
            _ = transition.beginPlayback(isFullscreen: true, changesSource: false, range: range, settings: settings)
            XCTAssertTrue(transition.hidesControls, "A retained \(range) preview still covers a range change.")
        }
    }

    func testPreviewQuestionFitsAroundItsChoicesInsteadOfFillingTheScreen() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: LiveTVPreviewIntroductionView(choose: { _ in }))
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        window.layoutIfNeeded()
        let focus = try XCTUnwrap(UIFocusSystem.focusSystem(for: window))
        let deadline = ContinuousClock.now + .seconds(5)
        while focus.focusedItem == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNotNil(focus.focusedItem)

        // FirstUseChoiceView's scroll viewport fills the screen. Measure the painted
        // question, buttons and footer together, including the space between them.
        let screen = window.bounds.size
        let width = Int(screen.width), height = Int(screen.height)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        defer { withExtendedLifetime(context) {} }
        context.clear(window.bounds)
        host.view.layer.render(in: context)
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var bounds = CGRect.null
        for y in 0..<height {
            let row = pixels.advanced(by: y * width * 4)
            guard let left = (0..<width).first(where: { row[$0 * 4 + 3] != 0 }),
                  let right = (0..<width).last(where: { row[$0 * 4 + 3] != 0 }) else { continue }
            bounds = bounds.union(CGRect(x: left, y: y, width: right - left + 1, height: 1))
        }
        XCTAssertFalse(bounds.isEmpty)
        XCTAssertLessThan(bounds.width, screen.width * 0.7)
        XCTAssertLessThan(bounds.height, screen.height / 2)

        var containers: [any UIFocusItemContainer] = [window]
        var seen = Set<ObjectIdentifier>()
        var choices = Set<ObjectIdentifier>()
        while let container = containers.popLast() {
            guard seen.insert(ObjectIdentifier(container)).inserted else { continue }
            let frame = container.coordinateSpace.convert(window.bounds, from: window)
            for item in container.focusItems(in: frame) {
                if let child = item.focusItemContainer { containers.append(child) }
                if let view = item as? UIView { containers.append(view) }
                if item.canBecomeFocused, !(item is UIScrollView) {
                    XCTAssertTrue(frame.contains(item.frame))
                    choices.insert(ObjectIdentifier(item))
                }
            }
        }
        XCTAssertEqual(choices.count, 2, "Both choices must be visible and focusable without scrolling.")
    }

    private func guideSettings() throws -> LiveTVViewSettingsStore {
        let suite = "PlaybackEntrySettings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let store = LiveTVViewSettingsStore(defaults: defaults)
        store.save(.init(keepWatchingWhileBrowsing: true, hasChosenAutoPreview: true, startsWithCategories: false))
        return store
    }

    func testFirstOpenAsksNothingAboutPreviewsAndFocusesTheGuide() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let probe = PlaybackEntryProbe()
        let suite = "FirstOpen.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        // Nothing saved: no preview choice, and the stored default still opens to Categories.
        let store = LiveTVViewSettingsStore(defaults: defaults)
        XCTAssertFalse(store.load().hasChosenAutoPreview)
        XCTAssertTrue(store.load().startsWithCategories)
        probe.settingsStore = store
        probe.active = true
        probe.phase = .active
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: PlaybackEntryFixture(probe: probe, player: { _ in AnyView(Color.black) }))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertNil(host.presentedViewController, "Apple TV has no live previews to ask about.")
        }
        XCTAssertNil(probe.input, "Opening the guide must not start playback.")
        XCTAssertNotNil(UIFocusSystem.focusSystem(for: window)?.focusedItem)
    }

    func testFocusedGuideMountsNoPictureAfterDestinationAndSceneBecomeActive() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let probe = PlaybackEntryProbe()
        probe.settingsStore = try guideSettings()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PlaybackEntryFixture(probe: probe))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        probe.active = true
        try await Task.sleep(for: .milliseconds(1_000))
        XCTAssertNil(probe.input, "Inactive scenes must not auto-preview")
        probe.phase = .active
        try await Task.sleep(for: .milliseconds(2_500))
        // The glass guide is the flat guide until Watch: focus alone never mounts a picture.
        XCTAssertNil(probe.input, "A focused guide must not start a preview")
        XCTAssertNotNil(UIFocusSystem.focusSystem(for: window)?.focusedItem)
    }

    func testUnlockedGuideStillMountsNoPictureUntilWatch() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let probe = PlaybackEntryProbe()
        probe.settingsStore = try guideSettings()
        probe.active = true
        probe.phase = .active
        probe.authorized = false
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PlaybackEntryFixture(probe: probe))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await Task.sleep(for: .milliseconds(1_000))
        XCTAssertNil(probe.input, "Locked profiles must not preview")
        probe.authorized = true
        try await Task.sleep(for: .milliseconds(2_500))
        XCTAssertNil(probe.input, "Unlocking must not start a preview; only Watch mounts a picture")
        XCTAssertNotNil(UIFocusSystem.focusSystem(for: window)?.focusedItem)
    }

    func testRadioChannelOpensFullScreenWithoutAPicture() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let probe = PlaybackEntryProbe()
        probe.settingsStore = try guideSettings()
        probe.active = true
        probe.phase = .active
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PlaybackEntryFixture(probe: probe))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        func wait(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertTrue(condition())
        }
        try await probe.watchFixture(until: .now + .seconds(5))
        try await wait { probe.input != nil }
        let pending = try XCTUnwrap(probe.input)
        XCTAssertFalse(pending.isExpanded, "Watch holds the guide until playback starts.")
        pending.playbackStarted()
        try await wait { probe.input?.isExpanded == true }
        LiveTVDebugRemote.shared.handle(url: try XCTUnwrap(URL(string: "plozz-debug://livetv/stop")))
        try await wait { probe.input == nil }
    }

    func testUpdatingAutoPreviewRetainsFullSizeWatchedPictureUntilStop() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let probe = PlaybackEntryProbe()
        let store = try guideSettings()
        probe.settingsStore = store
        probe.active = true
        probe.phase = .active
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PlaybackEntryFixture(probe: probe))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }

        func wait(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertTrue(condition())
        }
        try await probe.watchFixture(until: .now + .seconds(5))
        try await wait { probe.input != nil }
        let pending = try XCTUnwrap(probe.input)
        XCTAssertFalse(pending.isExpanded, "Watch holds the guide until the first frame.")
        pending.presentedFrameChanged(true)
        try await wait { probe.input?.isExpanded == true }
        let firstWatch = try XCTUnwrap(probe.input)
        firstWatch.returnToGuide()
        try await wait { probe.input?.isExpanded == false && !probe.pictureFrame.isEmpty }
        let background = try XCTUnwrap(probe.input)
        XCTAssertEqual(background.reportingID, firstWatch.reportingID)
        let header = probe.headerFrame
        for ratio: Double in [4 / 3, 2.39] {
            background.videoAspectRatioChanged(ratio)
            await Task.yield()
            // The glass guide always covers a full-canvas player, not a corner preview.
            XCTAssertEqual(probe.pictureFrame.width, window.bounds.width, accuracy: 1)
            XCTAssertEqual(probe.pictureFrame.height, window.bounds.height, accuracy: 1)
            XCTAssertEqual(probe.headerFrame, header)
            XCTAssertEqual(probe.input?.reportingID, background.reportingID)
        }

        background.tuneChannel(background.channel.id)
        try await wait { probe.input?.isExpanded == true }
        var settings = store.load()
        settings.chooseAutoPreview(false)
        store.save(settings)
        let watching = try XCTUnwrap(probe.input)
        XCTAssertTrue(watching.isExpanded)
        XCTAssertFalse(store.load().allowsAutomaticPreview)
        XCTAssertTrue(store.load().keepWatchingWhileBrowsing, "Explicit Watch is independent of auto-preview.")
        watching.returnToGuide()
        try await wait { probe.input?.isExpanded == false }
        XCTAssertEqual(probe.input?.reportingID, background.reportingID)
        LiveTVDebugRemote.shared.handle(url: try XCTUnwrap(URL(string: "plozz-debug://livetv/stop")))
        try await wait { probe.input == nil }
    }
}

@MainActor @Observable
private final class PlaybackEntryProbe {
    var active = false
    var phase = ScenePhase.inactive
    var authorized = true
    var input: LiveTVPlayback?
    var pictureFrame: CGRect = .zero
    var headerFrame: CGRect = .zero
    var playingID: UUID?
    var settingsStore: LiveTVViewSettingsStore?
    func watchFixture(until deadline: ContinuousClock.Instant) async throws {
        while headerFrame.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertFalse(headerFrame.isEmpty)
        XCTAssertNil(input, "Focus alone must not start playback.")
        let url = try XCTUnwrap(URL(string: "plozz-debug://livetv/tune?name=Fixture%20channel"))
        XCTAssertTrue(LiveTVDebugRemote.shared.handle(url: url))
    }

    let namespace = "LiveTVPlaybackEntry.\(UUID().uuidString)"
    let sources = PlaybackEntrySources()
    let approval = LiveTVSourceApprovalContext(
        profile: Profile(id: ProfileStore.defaultProfileID, name: "Fixture"),
        parentalPIN: nil, activeAccountIDs: []
    )
}

private struct PlaybackEntryFixture: View {
    let probe: PlaybackEntryProbe
    var loader = PlaybackEntryLoader()
    var player: ((LiveTVPlayback) -> AnyView)?

    var body: some View {
        LiveTVView(
            isActive: probe.active,
            usesNativeFullscreen: player != nil,
            viewSettingsStore: probe.settingsStore,
            sourceStore: probe.sources,
            isProfileAuthorized: { probe.authorized },
            sourceLoader: loader,
            preferencesNamespace: probe.namespace,
            sourceApprovalContext: { probe.approval }
        ) { input in
            Group {
                if let player { player(input) }
                else { Color.black }
            }
                .onAppear { probe.input = input }
                .onChange(of: input.isExpanded) { _, _ in probe.input = input }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { probe.pictureFrame = $0 }
                .onDisappear { probe.input = nil }
        }
        .backgroundPreferenceValue(LiveTVHeroBoundsKey.self) { anchors in
            GeometryReader { geometry in
                if let anchor = anchors["content"] {
                    let origin = geometry.frame(in: .global).origin
                    let header = geometry[anchor].offsetBy(dx: origin.x, dy: origin.y)
                    Color.clear.onChange(of: header, initial: true) { _, frame in probe.headerFrame = frame }
                }
            }
        }
        .environment(\.scenePhase, probe.phase)
        .environment(\.themePalette, .dark)
        .environment(\.colorScheme, .dark)
    }
}

private struct PlaybackEntrySources: LiveTVSourcesStoring {
    func load() throws -> LiveTVSourcesConfiguration {
        LiveTVSourcesConfiguration(playlists: [
            LiveTVPlaylistSource(
                id: "fixture", name: "Fixture",
                playlistURL: URL(string: "https://fixture.invalid/list.m3u")!
            )
        ])
    }
    func save(_ configuration: LiveTVSourcesConfiguration) throws {}
}

private struct PlaybackEntryLoader: LiveTVSourceLoading {
    var stream = URL(string: "https://fixture.invalid/channel.m3u8")!
    func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport {
        try LiveTVPlaylistParser(baseURL: url).parse("""
        #EXTM3U
        #EXTINF:-1 tvg-id="fixture",Fixture channel
        \(stream.absoluteString)
        """)
    }
    func loadGuide(
        from url: URL, channels: [LiveTVChannel], now: Date
    ) async throws -> LiveTVGuideImport {
        XCTFail("The fixture has no programme guide")
        throw LiveTVSourceImportError.invalidGuide
    }
}
