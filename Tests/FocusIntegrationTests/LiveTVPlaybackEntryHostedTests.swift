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
        let server = try IPTVTestHTTPServer { request in
            var response = source.response(to: request)
            // Join a running station with two chunks ready, then keep the origin's two-second cadence.
            if raw { response.initialChunks = 2 }
            return response
        }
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
                onPlaybackFailed: input.playbackFailed, outputGroup: group, outputID: input.paneID,
                isAudible: false, countsAsWatching: input.countsAsWatching, displayTransitionSettings: { settings },
                isAuthorized: input.isAuthorized))
        })
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let deadline = ContinuousClock.now + .seconds(30)
        while probe.playingID == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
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
        let readFrame = try output.frameReader()
        var last = FrameSample()
        func showsSpinner(_ view: UIView) -> Bool {
            guard !view.isHidden, view.alpha > 0 else { return false }
            if let activity = view as? UIActivityIndicatorView, activity.isAnimating { return true }
            return view.subviews.contains { showsSpinner($0) }
        }
        func sample(fullscreen: Bool, transition: () -> Void = {}) async throws -> FrameSample {
            let start = ContinuousClock.now
            let end = start + .seconds(2)
            let previous = last
            async let video = Self.sampleFrames(readFrame, after: previous, until: end)
            transition()
            var lastPoll = start, pollGap = Duration.zero, loading = false
            repeat {
                let poll = ContinuousClock.now
                pollGap = max(pollGap, lastPoll.duration(to: poll))
                lastPoll = poll
                loading = loading || engine.liveSnapshot.phase != .playing
                    || (fullscreen && host.presentedViewController?.viewIfLoaded.map(showsSpinner) == true)
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < end
            last = try await video
            print("GUIDE_SAMPLE fullscreen=\(fullscreen) frames=\(last.frames) gap=\(last.gap) ui_poll_gap=\(pollGap)")
            XCTAssertFalse(loading, "Unexpected playback activity \(fullscreen ? "after Select" : "before Select").")
            return last
        }
        let before = try await sample(fullscreen: false)
        XCTAssertGreaterThan(before.frames, 10)
        let after = try await sample(fullscreen: true) { preview.tuneChannel(preview.channel.id) }
        XCTAssertTrue(probe.input?.isExpanded == true)
        XCTAssertNotNil(host.presentedViewController)
        XCTAssertEqual(probe.input?.reportingID, preview.reportingID)
        XCTAssertTrue(engine.nowPlayingPlayer?.currentItem === item, "Select must not replace the playing item.")
        XCTAssertEqual(creations, 1)
        XCTAssertEqual(source.counts.opens, 1)
        if renditionDelay != nil { XCTAssertEqual(source.renditionReadsAtFirstMedia, 1) }
        XCTAssertGreaterThan(after.frames, 10)
        XCTAssertLessThan(after.gap, min(.milliseconds(300), before.gap + .milliseconds(150)))
        let watching = try XCTUnwrap(probe.input)
        let back = try await sample(fullscreen: false) { watching.returnToGuide() }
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
        if settings.localLiveRewind { XCTAssertNil(engine.liveSnapshot.seekableRange) }
    }

    private struct FrameSample: Sendable {
        var image: UInt64?
        var time = ContinuousClock.now
        var frames = 0
        var gap = Duration.zero
    }

    nonisolated private static func sampleFrames(
        _ read: @Sendable () -> UInt64?, after previous: FrameSample, until end: ContinuousClock.Instant
    ) async throws -> FrameSample {
        var sample = FrameSample(image: previous.image, time: previous.time)
        while ContinuousClock.now < end {
            if let image = read(), image != sample.image {
                let now = ContinuousClock.now
                sample.gap = max(sample.gap, sample.time.duration(to: now))
                sample.time = now
                sample.image = image
                sample.frames += 1
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        sample.gap = max(sample.gap, sample.time.duration(to: end))
        return sample
    }

    func testPlayingSDRPromotionOnlyCoversAnObservedDisplaySwitch() {
        let transition = LiveChannelDisplayTransition()
        defer { transition.reset() }
        let token = transition.beginPlayback(isFullscreen: true, changesSource: false, range: .sdr,
                                             retainsPresentedPreview: true, settings: .default)
        XCTAssertTrue(transition.preparePlaybackImmediatelyIfUnveiled(token))
        transition.update(range: .sdr, hasPresentedFrame: true, failed: false)
        XCTAssertFalse(transition.hidesControls)
        XCTAssertNil(transition.exitKindForCurrentPlayback(range: .sdr, settings: .default))
        transition.displayWillSwitch()
        XCTAssertTrue(transition.hidesControls)
        XCTAssertEqual(transition.exitKindForCurrentPlayback(range: .sdr, settings: .default), .frameRate)
        for range in [SourceDynamicRange.hdr10, .hlg, .dolbyVision] {
            _ = transition.beginPlayback(isFullscreen: true, changesSource: false, range: range,
                                         retainsPresentedPreview: true, settings: .default)
            XCTAssertTrue(transition.hidesControls, "A retained \(range) preview still covers a range change.")
        }
    }

    func testPreviewQuestionFitsAroundItsChoicesInsteadOfFillingTheScreen() {
        let screen = CGSize(width: 1920, height: 1080)
        let host = UIHostingController(rootView: LiveTVPreviewIntroductionView(choose: { _ in }))
        let size = host.sizeThatFits(in: screen)
        XCTAssertLessThan(size.width, screen.width * 0.7)
        XCTAssertLessThan(size.height, screen.height / 2)
    }

    private func guideSettings() throws -> LiveTVViewSettingsStore {
        let suite = "PlaybackEntrySettings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let store = LiveTVViewSettingsStore(defaults: defaults)
        store.save(.init(hasChosenAutoPreview: true, startsWithCategories: false))
        return store
    }

    func testUpgradedPreviewChoiceSurvivesLeavingAndBackgroundingWithoutPlayback() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let probe = PlaybackEntryProbe()
        let suite = "PreviewChoiceLifecycle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: "com.plozz.liveTV.view.hasChosenAutoPreview")
        defaults.set(true, forKey: "com.plozz.liveTV.view.autoPreview")
        let store = LiveTVViewSettingsStore(defaults: defaults)
        var settings = store.load()
        settings.startsWithCategories = false
        store.save(settings)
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
            defaults.removePersistentDomain(forName: suite)
        }
        for stage in 0..<3 {
            try await Task.sleep(for: .seconds(1))
            XCTAssertNil(probe.input, "No automatic player before the choice, stage \(stage)")
            XCTAssertFalse(store.load().hasChosenAutoPreview)
            if stage == 0 { probe.phase = .background }
            if stage == 1 { probe.phase = .active; probe.active = false }
        }
        probe.active = true
        let host = try XCTUnwrap(window.rootViewController)
        var deadline = ContinuousClock.now + .seconds(5)
        while host.presentedViewController == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNotNil(host.presentedViewController)
        XCTAssertNil(probe.input)
        XCTAssertFalse(store.load().hasChosenAutoPreview)

        probe.active = false
        deadline = ContinuousClock.now + .seconds(5)
        while host.presentedViewController != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(host.presentedViewController)
    }

    func testPreviewStartsAfterDestinationAndSceneBecomeActive() async throws {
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
        let deadline = ContinuousClock.now + .seconds(5)
        while probe.input == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let input = try XCTUnwrap(probe.input, "A visible, focused guide must begin preview after activation")
        XCTAssertFalse(input.isExpanded)
        XCTAssertTrue(input.isPlaybackActive)
        XCTAssertNotNil(UIFocusSystem.focusSystem(for: window)?.focusedItem)
    }

    func testUnlockStartsPreviewAndAllowsExplicitWatch() async throws {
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
        var deadline = ContinuousClock.now + .seconds(5)
        while probe.input == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let input = try XCTUnwrap(probe.input, "Unlocking must restore preview availability")
        XCTAssertTrue(input.isAuthorized)
        XCTAssertTrue(input.isPlaybackActive)
        XCTAssertFalse(input.isExpanded)
        XCTAssertNotNil(UIFocusSystem.focusSystem(for: window)?.focusedItem)

        input.tuneChannel(input.channel.id)
        deadline = ContinuousClock.now + .seconds(5)
        while probe.input?.isExpanded != true, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let watching = try XCTUnwrap(probe.input)
        XCTAssertTrue(watching.isExpanded)
        XCTAssertTrue(watching.countsAsWatching)
        XCTAssertEqual(watching.channel.id, input.channel.id)
    }

    func testUpdatingPreviewPlacementRetainsThePlayerAndOffStopsOnlyGuidePlayback() async throws {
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
        try await wait { probe.input != nil && abs(probe.pictureFrame.width - window.bounds.width) < 1 }
        let background = try XCTUnwrap(probe.input)
        var settings = store.load()
        settings.choosePreviewStyle(.topRight)
        store.save(settings)
        try await wait { probe.pictureFrame.width > 0 && probe.pictureFrame.width < window.bounds.width / 2 }
        for ratio: Double in [4 / 3, 2.39] {
            background.videoAspectRatioChanged(ratio)
            try await wait {
                let frame = probe.pictureFrame
                let right = window.bounds.maxX - frame.maxX
                let bottom = probe.headerFrame.maxY + LiveTVLayout.sectionGap - frame.maxY
                return frame.height > 0 && abs(frame.width / frame.height - ratio) < 0.001
                    && abs(frame.minY - right) < 1 && abs(bottom - right) < 1
            }
            XCTAssertEqual(probe.input?.reportingID, background.reportingID)
        }

        background.tuneChannel(background.channel.id)
        try await wait { probe.input?.isExpanded == true }
        settings.choosePreviewStyle(.off)
        store.save(settings)
        let watching = try XCTUnwrap(probe.input)
        XCTAssertTrue(watching.isExpanded)
        XCTAssertTrue(settings.previewAfterWatching, "The stored return preference is independent of placement.")
        watching.returnToGuide()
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
                else { Color.black.preference(key: LiveTVPreviewVideoKey.self, value: input.reportingID) }
            }
                .onPreferenceChange(LiveTVPreviewVideoKey.self) { probe.playingID = $0 }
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
