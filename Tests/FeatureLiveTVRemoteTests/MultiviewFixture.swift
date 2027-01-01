import CoreModels
import CoreUI
import CoreVideo
import FeatureLiveTVCore
import FeaturePlayback
import SwiftUI
import UIKit
import os.signpost
import ObjectiveC
import CryptoKit
@testable import FeatureLiveTV
@testable import FeatureLiveTVCore
@testable import AppShell

private enum MultiviewFixtureCatalog {
    static let delaysPreparation = ProcessInfo.processInfo.arguments.contains("--pending-multiview-fixture")
    static let channels = (1...4).map {
        LiveTVChannel(
            id: "sports-\($0)", number: $0, name: "Sports \($0)",
            category: ProcessInfo.processInfo.arguments.contains("--multiview-categories") && $0 > 2 ? "News" : "Sports",
            symbol: "tv", accent: $0, source: delaysPreparation && $0 == 2 ? .jellyfin : .iptv, tagline: "",
            streamURL: URL(string: "https://example.invalid/sports-\($0).m3u8")!,
            configuredSourceID: delaysPreparation && $0 == 2 ? "fixture" : nil
        )
    }
}

private actor MultiviewFixturePendingProvider: ServerLiveTVProviding {
    private var released = false
    private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

    func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        .init(status: .available, channelCount: 1)
    }

    func liveTVChannels() async throws -> [ServerLiveTVChannel] { [] }

    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] { [] }

    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        let request = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if released {
                    continuation.resume()
                } else {
                    waiters[request] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancel(request) }
        }
        try Task.checkCancellation()
        return MultiviewFixtureLease(playbackSource: .publicURL(
            try SecretFreeURLSource(url: URL(string: "https://example.invalid/\(id).m3u8")!)
        ))
    }

    func release() {
        released = true
        let pending = Array(waiters.values)
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    private func cancel(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}

private struct MultiviewFixtureLease: LiveTVStreamLease {
    let playbackSource: PlaybackSource
    func report(_ update: LiveTVPlaybackUpdate) async {}
    func close() async {}
}

@MainActor
private final class MultiviewFixtureState {
    let primary = LiveTVPlaybackPreparation()
    let output = LiveChannelOutputGroup()
    let pendingProvider = MultiviewFixturePendingProvider()
    lazy var coordinator = LiveTVMultiviewCoordinator(
        primary: primary,
        makePreparation: { [pendingProvider] in
            LiveTVPlaybackPreparation(serverProviderResolver: { _ in
                LiveTVAuthorizedServerProvider(
                    accountID: "fixture", authorizationID: "fixture", kind: .jellyfin,
                    provider: pendingProvider
                )
            })
        },
        reference: { id in
            guard MultiviewFixtureCatalog.delaysPreparation, id == "sports-2" else { return nil }
            return LiveTVServerChannelReference(
                sourceID: "fixture", accountID: "fixture", authorizationID: "fixture", channelID: id
            )
        },
        authorizes: { _, _ in true }, recordWatched: { _ in }
    )
    var engines: [MultiviewFixtureEngine] = []

    let channels = MultiviewFixtureCatalog.channels
    let guide = LiveTVModel(now: Date(), channels: MultiviewFixtureCatalog.channels)
    let guideImports = LiveTVImportModel(configuration: .init())

    func makeEngine() -> MultiviewFixtureEngine {
        let engine = MultiviewFixtureEngine(number: engines.count + 1)
        engines.append(engine)
        return engine
    }

    func playerItems(withPrograms: Bool) -> [LiveChannelOnNowItem] {
        channels.map {
            $0.playerItem(program: withPrograms ? guide.currentProgram(for: $0.id)?.playerInfo : nil)
        }
    }

    var metrics: String {
        "Engines \(engines.count) loads \(engines.reduce(0) { $0 + $1.loads }) " +
            "stops \(engines.reduce(0) { $0 + $1.stops }) " +
            "audible \(engines.filter { $0.audible && $0.status != .idle }.count)"
    }
}

struct MultiviewFixture: View {
    @State private var state = MultiviewFixtureState()
    @State private var isFavorite = false
    @State private var channelSelection: LiveTVMultiviewSelection?
    @State private var focusPresented = false
    @State private var nativeFocusedPaneID: UUID?
    @State private var focusRequest = 0
    @State private var backRequest = 0
    @State private var requestedFocusID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func videoCardFocus(for pane: LiveTVMultiviewPane, frame: CGRect) -> VideoCardFocus? {
        let coordinator = state.coordinator
        guard coordinator.isEnabled, channelSelection == nil,
              coordinator.expandedPaneID == nil || coordinator.expandedPaneID == pane.id else { return nil }
        let effect = focusPresented && coordinator.expandedPaneID == nil
        return VideoCardFocus(
            identifier: "live-multiview-pane-\(pane.id.uuidString)",
            title: pane.channel?.name ?? "", audible: pane.id == coordinator.audiblePaneID,
            presentsEffect: effect,
            cornerRadius: coordinator.expandedPaneID == nil ? LiveTVMultiviewGeometry.videoCornerRadius : 0,
            horizontalInset: effect ? LiveTVMultiviewGeometry.focusInset(for: frame.width) : 0,
            request: focusRequest, prefersFocus: pane.id == (requestedFocusID ?? coordinator.audiblePaneID),
            focused: { value in
                if value { nativeFocusedPaneID = pane.id }
                else if nativeFocusedPaneID == pane.id { nativeFocusedPaneID = nil }
            },
            activate: {
                coordinator.selectAudio(pane.id)
                coordinator.promote(pane.id)
            },
            promote: { coordinator.promote(pane.id) },
            replace: { channelSelection = .replace(pane.id) },
            remove: coordinator.panes.count > 1 ? { coordinator.remove(pane.id) } : nil,
            back: { backRequest &+= 1 },
            caption: AnyView(LiveTVMultiviewFocusCaption(
                channel: pane.channel, isFocused: focusPresented && nativeFocusedPaneID == pane.id)))
    }

    var body: some View {
        GeometryReader { geometry in
            let coordinator = state.coordinator
            let bounds = LiveTVPreviewLayout(size: geometry.size, safeAreaInsets: geometry.safeAreaInsets).bounds
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()
                ForEach(coordinator.panes) { pane in
                    if let prepared = pane.preparation.current {
                        let slot = coordinator.isEnabled ? LiveTVMultiviewGeometry.frame(
                            for: pane.id, panes: coordinator.panes.map(\.id),
                            primary: coordinator.primaryPaneID, layout: coordinator.layout,
                            corner: coordinator.corner, insetSize: coordinator.insetSize,
                            expanded: coordinator.expandedPaneID, size: bounds.size,
                            isEditing: coordinator.isEditingLayout,
                            aspectRatio: pane.videoAspectRatio.map { CGFloat($0) },
                            aspectRatios: LiveTVMultiviewGeometry.aspectRatios(in: coordinator.panes)
                        ).offsetBy(dx: bounds.minX, dy: bounds.minY) : CGRect(origin: .zero, size: geometry.size)
                        let roundsPicture = coordinator.isEnabled && coordinator.expandedPaneID == nil
                        let frame = roundsPicture ? LiveTVMultiviewGeometry.contentFrame(
                            in: slot, aspectRatio: pane.videoAspectRatio.map { CGFloat($0) }) : slot
                        let focus = videoCardFocus(for: pane, frame: frame)
                        let containerFrame = LiveTVMultiviewGeometry.focusContainerFrame(
                            for: frame, horizontalInset: focus?.horizontalInset ?? 0, layout: coordinator.layout)
                        LiveChannelPlayerView(
                            channelID: prepared.channel.id, title: prepared.channel.name,
                            input: prepared.input, logoURL: nil,
                            makeEngine: { state.makeEngine() },
                            onPreviousChannel: {}, onNextChannel: {},
                            isFavorite: isFavorite,
                            canToggleFavorite: ProcessInfo.processInfo.arguments.contains("--visual-focus-fixture"),
                            onToggleFavorite: { isFavorite.toggle() },
                            isExpanded: !coordinator.isEnabled,
                            usesNativeFullscreen: !coordinator.isEnabled,
                            onReturnToGuide: {},
                            reportingID: prepared.id,
                            onVideoAspectRatioChange: {
                                coordinator.updateVideoAspectRatio($0, paneID: pane.id, preparedID: prepared.id)
                            },
                            onMultiview: {
                                guard coordinator.begin() else { return false }
                                channelSelection = .add
                                return true
                            },
                            outputGroup: state.output, outputID: pane.id,
                            isAudible: pane.id == coordinator.audiblePaneID,
                            countsAsWatching: coordinator.isEnabled,
                            isMultiview: coordinator.isEnabled,
                            displayTransitionSettings: {
                                PlaybackSettings(fadeOnDynamicRangeChange: false, fadeOnFrameRateChange: false)
                            },
                            program: state.guide.currentProgram(for: prepared.channel.id)?.playerInfo,
                            loadOnNow: { state.playerItems(withPrograms: true) },
                            onTuneChannel: { _ in },
                            guideOverlay: { embedding in
                                AnyView(LiveTVPlayerGuideOverlay(
                                    model: state.guide, imports: state.guideImports,
                                    playingChannelID: prepared.channel.id,
                                    libraryCatalog: nil, loadLibraryGuide: nil,
                                    embedding: embedding, tune: { _ in }
                                ))
                            }
                        )
                        .modifier(LiveTVVideoPlacement(frame: containerFrame, focus: focus))
                        .animation(nil, value: focusPresented)
                        .animation(coordinator.isEditingLayout ? nil : (reduceMotion ? nil : MultiviewMotion.animation),
                                   value: coordinator.isEditingLayout)
                        .animation(reduceMotion ? nil : MultiviewMotion.animation, value: frame)
                        .zIndex(coordinator.isEnabled && coordinator.expandedPaneID == nil && pane.preparation.failure == nil
                            ? (pane.id != coordinator.primaryPaneID ? 4 : 3) : 0)
                        .allowsHitTesting(channelSelection == nil
                            && (coordinator.expandedPaneID == nil || coordinator.expandedPaneID == pane.id))
                        .accessibilityHidden(channelSelection != nil
                            || (coordinator.expandedPaneID != nil && coordinator.expandedPaneID != pane.id))
                        .opacity(coordinator.expandedPaneID == nil || coordinator.expandedPaneID == pane.id ? 1 : 0)
                    }
                }
                if coordinator.isEnabled && channelSelection == nil {
                    LiveTVMultiviewOverlay(
                        coordinator: coordinator,
                        onFocusPresentationChange: { focusPresented = $0 },
                        nativeFocusedPaneID: nativeFocusedPaneID,
                        onRestoreVideoFocus: {
                            requestedFocusID = coordinator.audiblePaneID
                            focusRequest &+= 1
                        },
                        onRequestVideoFocus: {
                            requestedFocusID = $0
                            focusRequest &+= 1
                        },
                        backRequest: backRequest,
                        exit: { _ = coordinator.exit() },
                        returnToGuide: { _ = coordinator.exit() },
                        addChannel: { channelSelection = .add },
                        replaceChannel: { channelSelection = .replace($0) },
                        isFavorite: isFavorite, toggleFavorite: { isFavorite.toggle() }
                    )
                    .frame(width: bounds.width, height: bounds.height)
                    .position(x: bounds.midX, y: bounds.midY)
                    .zIndex(2)
                }
                if let channelSelection {
                    MultiviewGuideFixture(
                        model: state.guide, imports: state.guideImports, selection: channelSelection,
                        selectedIDs: Set(coordinator.panes.compactMap { $0.channel?.id }),
                        cancel: { self.channelSelection = nil }
                    ) { channel in
                        channelSelection.apply(channel, to: coordinator)
                        self.channelSelection = nil
                    }
                    .frame(width: bounds.width, height: bounds.height)
                    .position(x: bounds.midX, y: bounds.midY)
                    .zIndex(2)
                }
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    VStack {
                        Text(verbatim: state.metrics)
                            .font(.caption2)
                            .accessibilityIdentifier("multiview-fixture-metrics")
                            .accessibilityValue(state.engines.first?.motionWidths ?? "")
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 16)
                }
                .allowsHitTesting(false)
                .zIndex(3)
            }
        }
        .environment(\.colorScheme, .dark)
        .tint(.white)
        .environment(\.plozzReducePanelGlass,
                     ProcessInfo.processInfo.arguments.contains("--reduce-panel-glass"))
        .task {
            _ = await state.primary.prepare(
                state.channels[0], isAuthorized: { true }, accept: { true }
            )
        }
        .onPlayPauseCommand {
            if MultiviewFixtureCatalog.delaysPreparation {
                Task { await state.pendingProvider.release() }
            }
        }
        .background { MultiviewFocusDiagnostics() }
    }
}

private struct MultiviewGuideFixture: View {
    let model: LiveTVModel
    let imports: LiveTVImportModel
    let selection: LiveTVMultiviewSelection
    let selectedIDs: Set<String>
    let cancel: () -> Void
    let select: (LiveTVChannel) -> Void
    @State private var guideSelection = LiveTVGuideHeroSelection()
    @State private var controlsActive = false
    @State private var guideHasFocus = false
    @State private var guideOffset: TimeInterval = 0
    @State private var timeAnchor = Date()
    @State private var timelineOffset: CGFloat = 0
    @State private var restoresFocus = true

    var body: some View {
        VStack(spacing: 24) {
            LiveTVMultiviewGuideSelectionHeader(selection: selection, cancel: cancel)
            LiveTVBrowser(
                model: model, imports: imports, selection: guideSelection, railActive: $controlsActive, hasFocus: $guideHasFocus,
                topRequest: 0, nowRequest: 0, guideOffset: $guideOffset,
                timeAnchor: $timeAnchor, timelineOffset: $timelineOffset,
                restoreFocusRequest: 1, isPresented: true, isRestoringFocus: restoresFocus,
                restoresPlaybackFocus: false, watchOrigin: nil,
                focusRestored: { _ in restoresFocus = false },
                tune: { row in if let channel = model.channel(id: row.channelID) { select(channel) } },
                details: { _ in }, openControls: {}, openSources: {}, openGuideTime: {},
                openToolbar: cancel, isLoading: false, loadFailed: false, reload: {},
                selectionAction: selection.title, selectedChannelIDs: selectedIDs
            )
        }
        .padding(60)
        .background(.black)
    }
}

private enum LiveTVRootFixtureStorage {
    static let testsInstantGuideEscape = ProcessInfo.processInfo.arguments.contains("--instant-guide-escape-fixture")
    /// `--live-root-upcoming`: every channel has later programmes after the one on now, all starting on the same half-hour grid, so
    /// the reminders UI has cells to act on: "Evening Highlights" (an hour), "Late Night Sports Roundup Extended Edition" (a short,
    /// long-titled cell: the bell alone fits there) and "Overnight Replay". The channels share start times, so one-reminder-per-start
    /// can be seen across rows. The toast and the transient status are hosted too (`reminder-toast-probe`).
    static let upcoming = ProcessInfo.processInfo.arguments.contains("--live-root-upcoming")
    /// `--live-root-filters`: a profile namespace made for this launch, with four Smart Guides already in it (the three below and the
    /// Debug seed "Canada News"), so the filter list's order, options and move mode start from the same list every time.
    static let filterNamespace: String? = {
        guard ProcessInfo.processInfo.arguments.contains("--live-root-filters") else { return nil }
        let namespace = "live-root-filters-\(UUID().uuidString)"
        let sports = [LiveTVFilterTagCatalog.tagID("Sports")]
        let delta = headingNavigation ? [LiveTVFavoriteFilter(id: "fixture-delta", tagIDs: [LiveTVFilterTagCatalog.tagID("News")], name: "Delta")] : []
        try? LiveTVFavoriteFilterStore(namespace: namespace).save(["Alpha", "Bravo", "Charlie"].map {
            LiveTVFavoriteFilter(id: "fixture-\($0.lowercased())", tagIDs: sports, name: $0)
        } + delta)
        return namespace
    }()
    /// `--live-root-heading-nav`: 24 channels ("Row 1" to "Row 24") with half-hour programmes on the local grid, from an hour back to
    /// twelve hours ahead, so paging, a row scrolled away and the end of the list can be reached. A programme's title ends in
    /// "row-<n>@<start, seconds since 1970>", so any row's programme on now follows from one the test has seen.
    /// Row 1 is News and the rest Sports, so the Sports filters (Alpha, Bravo, Charlie) leave row 1 out and "Delta" (News) keeps
    /// only row 1.
    static let headingNavigation = ProcessInfo.processInfo.arguments.contains("--live-root-heading-nav")
    /// `--live-root-early-end` (with `--live-root-heading-nav`): each half hour is a 25-minute programme and a 5-minute "Update",
    /// so a programme ends before the guide rolls past it.
    static let earlyEnd = ProcessInfo.processInfo.arguments.contains("--live-root-early-end")
    static let headingChannels = (1...24).map {
        LiveTVChannel(
            id: "row-\($0)", number: $0, name: "Row \($0)", category: $0 == 1 ? "News" : "Sports", symbol: "tv", accent: $0 % 5,
            source: .iptv, tagline: "", streamURL: URL(string: "https://example.invalid/row-\($0).m3u8")!)
    }
    static let preferences: LiveTVPreferencesStore = {
        let suite = "com.thatcube.Plozz.MultiviewGuideFixture"
        let defaults = UserDefaults(suiteName: suite)!
        if !ProcessInfo.processInfo.arguments.contains("--preserve-multiview-favorites") {
            defaults.removePersistentDomain(forName: suite)
        }
        return LiveTVPreferencesStore(defaults: defaults)
    }()
}

struct LiveTVRootFixture: View {
    @State private var isActive = true
    @State private var hostRevision = 0
    @State private var state = MultiviewFixtureState()
    @State private var profiles = ProfilesModel(store: SourceSmokeProfiles())
    @State private var sources: SourceSmokeStore
    @State private var imports: LiveTVImportModel
    @State private var hidesNavigation = false
    @State private var nativeSelection = NavigationRailDestination.liveTV
    @State private var nativeHandoff = NavigationDestinationFocusHandoff()
    @State private var pinnedChrome = NavigationChromeModel()
    /// The app's transient status toast, hosted for `--live-root-upcoming` so "Reminder set · …" is drawn and can be read back.
    @State private var statusPresenter = TransientStatusPresenter(displayDuration: .seconds(4))
    @State private var toastLog: [String] = []
    private var usesNativeFullscreen: Bool {
        !ProcessInfo.processInfo.arguments.contains("--inline-live-tv")
    }

    init() {
        let configuration = LiveTVSourcesConfiguration(playlists: [
            LiveTVPlaylistSource(
                id: "fixture", name: "Fixture sports",
                playlistURL: URL(string: "https://example.invalid/channels.m3u")!,
                guideURLs: [URL(string: "https://example.invalid/guide.xml")!]
            )
        ])
        _sources = State(initialValue: SourceSmokeStore(configuration: configuration))
        _imports = State(initialValue: LiveTVImportModel(
            configuration: configuration, loader: LiveTVRootFixtureLoader()
        ))
    }

    @ViewBuilder
    var body: some View {
        if ProcessInfo.processInfo.arguments.contains("--live-root-pinned-guide") {
            NavigationRailShell(
                profile: profiles.activeProfile, entries: [], destinations: [.home, .liveTV, .settings],
                selection: $nativeSelection, onOpenProfileSwitcher: {}, chrome: pinnedChrome,
                content: guide, contentDestination: .liveTV
            )
        } else if ProcessInfo.processInfo.arguments.contains("--multiview-native-sidebar") {
            NativeSidebarNavigation(
                selection: nativeSelection, handoff: nativeHandoff,
                content: TabView(selection: $nativeSelection) {
                    Tab("Home", systemImage: "house", value: NavigationRailDestination.home) {
                        Button("Fixture home") {}
                    }
                    Tab("Live TV", systemImage: "tv", value: NavigationRailDestination.liveTV) {
                        NativeSidebarFocusDestination(
                            destination: .liveTV, selection: nativeSelection,
                            handoff: nativeHandoff, content: guide)
                    }
                }.tabViewStyle(.sidebarAdaptable))
                .environment(\.layoutDirection, ProcessInfo.processInfo.arguments.contains("--multiview-rtl")
                    ? .rightToLeft : .leftToRight)
        } else {
            guide
        }
    }

    private var guide: some View {
        RetainedFullscreenWorkspace { guideContent }
            .ignoresSafeArea()
            .task {
                // `--live-root-search=<words>`: the search a Siri request or `plozz://livetv/search` link opens.
                let prefix = "--live-root-search="
                if let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }) {
                    LiveTVLinkRouter.shared.deliver(.search(String(raw.dropFirst(prefix.count))))
                }
            }
    }

    private var liveTVContent: some View {
        LiveTVView(
            isActive: isActive,
            usesNativeFullscreen: usesNativeFullscreen,
            preferencesStore: LiveTVRootFixtureStorage.preferences,
            viewSettingsStore: LiveTVRootFixtureSettings(),
            sourceStore: sources,
            serverAuthorizationID: "fixture-\(hostRevision)",
            onExpandedChange: { hidden in
                hidesNavigation = hidden
                // Pinned, the shell's rail follows the screen as `MainTabView.updateLiveTVChrome` makes it in the app.
                if ProcessInfo.processInfo.arguments.contains("--live-root-pinned-guide") {
                    pinnedChrome.setStackDepth(hidden ? 1 : 0)
                }
            },
            importModel: imports,
            profileID: profiles.activeProfileID,
            preferencesNamespace: LiveTVRootFixtureStorage.filterNamespace ?? profiles.activeNamespace,
            sourceApprovalContext: { [profiles] in LiveTVSourceApprovalContext(profiles: profiles) }
        ) { playback in
            LiveChannelPlayerView(
                channelID: playback.channel.id, title: playback.channel.name,
                input: playback.input, logoURL: nil,
                makeEngine: { state.makeEngine() },
                onPreviousChannel: playback.previousChannel, onNextChannel: playback.nextChannel,
                isFavorite: playback.isFavorite, canToggleFavorite: playback.canToggleFavorite,
                onToggleFavorite: playback.onToggleFavorite,
                isExpanded: playback.isExpanded,
                usesNativeFullscreen: usesNativeFullscreen && !playback.isMultiview,
                isActive: playback.isPlaybackActive, onReturnToGuide: playback.returnToGuide,
                playPauseRequest: playback.playPauseRequest, onPlaybackStarted: playback.playbackStarted,
                reportingID: playback.reportingID, onPlaybackUpdate: playback.playbackUpdate,
                onPlaybackFailed: playback.playbackFailed,
                onVideoAspectRatioChange: playback.videoAspectRatioChanged,
                onMultiview: playback.canOpenMultiview ? playback.openMultiview : nil,
                outputGroup: state.output, outputID: playback.paneID, isAudible: playback.isAudible,
                countsAsWatching: playback.countsAsWatching, isMultiview: playback.isMultiview,
                displayTransitionSettings: {
                    // An SDR stub with frame-rate fade enabled exercises the old exit-veil
                    // eligibility without claiming a physical display-mode change.
                    PlaybackSettings(fadeOnDynamicRangeChange: false,
                                     fadeOnFrameRateChange: LiveTVRootFixtureStorage.testsInstantGuideEscape)
                },
                isAuthorized: playback.isAuthorized
            )
        }
    }

    @ViewBuilder
    private var navigationContent: some View {
        if usesNativeFullscreen {
            NavigationStack { liveTVContent }
        } else {
            liveTVContent
        }
    }

    private var guideContent: some View {
        navigationContent
        .modifier(ReminderToastHost(
            isEnabled: LiveTVRootFixtureStorage.upcoming, presenter: statusPresenter, log: $toastLog))
        .environment(profiles)
        .transformEnvironment(\.plozzNavigationContentInset) {
            if ProcessInfo.processInfo.arguments.contains("--multiview-navigation-insets") { $0 = 100 }
        }
        .transformEnvironment(\.plozzTopNavigationContentInsets) {
            if ProcessInfo.processInfo.arguments.contains("--multiview-navigation-insets") {
                $0 = EdgeInsets(top: 160, leading: 100, bottom: 0, trailing: 100)
            }
        }
        .overlay(alignment: .topTrailing) {
            if ProcessInfo.processInfo.arguments.contains("--loading-multiview-fixture") {
                Button("Release pictures") { state.engines.forEach { $0.presentFirstFrame() } }
                    .accessibilityIdentifier("multiview-fixture-release-pictures")
                    .padding(24)
            }
            if isActive && !ProcessInfo.processInfo.arguments.contains("--visual-focus-fixture") {
                HStack {
                    Button("Refresh host") { hostRevision += 1 }
                        .accessibilityIdentifier("live-root-fixture-refresh")
                        .accessibilityValue(String(hostRevision))
                    Button("Leave Live TV") { isActive = false }
                        .accessibilityIdentifier("live-root-fixture-leave")
                }
                .padding()
            }
        }
        .overlay(alignment: .top) {
            if !GuideNavigationRecorder.enabled {
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    Text(verbatim: state.metrics)
                        .font(.caption2)
                        .accessibilityIdentifier("multiview-fixture-metrics")
                        .accessibilityValue(state.engines.first?.motionWidths ?? "")
                    Text(hidesNavigation ? "Navigation hidden" : "Navigation visible")
                        .accessibilityIdentifier("multiview-fixture-navigation")
                    if ProcessInfo.processInfo.arguments.contains("--motion-fixture") {
                        Text(verbatim: "Picture motion")
                            .accessibilityIdentifier("multiview-fixture-picture-motion")
                            .accessibilityValue(state.engines.map(\.motionFrames).joined(separator: "|"))
                    }
                }
                .padding(.top, 16)
                .allowsHitTesting(false)
            }
        }
        .background {
            if GuideNavigationRecorder.enabled { GuideNavigationRecorder() }
            else { MultiviewFocusDiagnostics() }
            if GlassPagesProbe.enabled { GlassPagesProbe() }
        }
    }
}

/// Hosts the app's transient status toast above the guide and records every toast's words, newest last, in a nearly invisible
/// element (`reminder-toast-probe`): the toast itself is gone after a few seconds, the probe is what the remote tests read.
private struct ReminderToastHost: ViewModifier {
    let isEnabled: Bool
    let presenter: TransientStatusPresenter
    @Binding var log: [String]

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .transientStatusOverlay(presenter: presenter)
                .onChange(of: presenter.message) { _, message in
                    guard let message else { return }
                    log.append("\(log.count + 1): \(String(localized: message.text))")
                }
                .overlay(alignment: .bottomTrailing) {
                    Text(verbatim: log.joined(separator: "\n"))
                        .font(.system(size: 6))
                        .opacity(0.02)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("reminder-toast-probe")
                }
        } else {
            content
        }
    }
}

private struct MultiviewFocusDiagnostics: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {}

    static func dismantleUIView(_ view: Probe, coordinator: ()) {
        view.stop()
    }

    final class Probe: UIView {
        private var timer: Timer?
        private let report = UILabel()
        private let focusHistory = UILabel()
        private var focusEvents: [String] = []
        private let guideMotion = UILabel()
        private var guideSamples: [[CGFloat]] = []
        private weak var guide: UICollectionView?
        private var displayLink: CADisplayLink?

        private final class Clock: NSObject {
            weak var probe: Probe?
            init(_ probe: Probe) { self.probe = probe }
            @objc func sample(_ link: CADisplayLink) {
                guard let probe else { link.invalidate(); return }
                probe.sampleGuide()
            }
        }

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            report.accessibilityIdentifier = "multiview-fixture-focus-diagnostics"
            report.font = .systemFont(ofSize: 10)
            report.textColor = .white
            report.isUserInteractionEnabled = false
            focusHistory.accessibilityIdentifier = "multiview-fixture-focus-history"
            focusHistory.text = "Focus history"
            focusHistory.font = .systemFont(ofSize: 10)
            focusHistory.textColor = .white
            focusHistory.isUserInteractionEnabled = false
            guideMotion.accessibilityIdentifier = "multiview-fixture-guide-motion"
            guideMotion.text = "Guide motion"
            guideMotion.font = .systemFont(ofSize: 10)
            guideMotion.textColor = .white
            guideMotion.isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            stop()
            guard let window else { return }
            report.frame = CGRect(x: 80, y: window.bounds.height - 32, width: window.bounds.width - 160, height: 20)
            window.addSubview(report)
            if ProcessInfo.processInfo.arguments.contains("--motion-fixture") {
                guideMotion.frame = report.frame.offsetBy(dx: 0, dy: -44)
                window.addSubview(guideMotion)
                let link = CADisplayLink(target: Clock(self), selector: #selector(Clock.sample(_:)))
                displayLink = link
                link.add(to: .main, forMode: .common)
            }
            if ProcessInfo.processInfo.arguments.contains("--focus-history-fixture") {
                focusHistory.frame = report.frame.offsetBy(dx: 0, dy: -22)
                window.addSubview(focusHistory)
                NotificationCenter.default.addObserver(
                    self, selector: #selector(recordFocus(_:)),
                    name: UIFocusSystem.didUpdateNotification, object: nil)
            }
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sample() }
            }
            sample()
        }

        func stop() {
            timer?.invalidate()
            timer = nil
            report.removeFromSuperview()
            focusHistory.removeFromSuperview()
            guideMotion.removeFromSuperview()
            displayLink?.invalidate()
            displayLink = nil
            NotificationCenter.default.removeObserver(self)
        }

        private func sampleGuide() {
            guard let window else { return }
            if guide?.window !== window {
                func find(_ view: UIView) -> UICollectionView? {
                    if let collection = view as? UICollectionView,
                       collection.collectionViewLayout is LiveTVGuideCollectionLayout { return collection }
                    return view.subviews.lazy.compactMap(find).first
                }
                guide = find(window)
            }
            guard let guide, let presented = guide.layer.presentation() else { return }
            let frame = presented.convert(presented.bounds, to: window.layer.presentation() ?? window.layer)
            var opacity: CGFloat = 1
            var layer: CALayer? = presented
            while let current = layer {
                opacity *= current.isHidden ? 0 : CGFloat(current.opacity)
                layer = current.superlayer
            }
            let sample = [frame.minX, frame.minY, frame.width, frame.height, opacity]
            guard guideSamples.last != sample else { return }
            guideSamples.append(sample)
            if guideSamples.count > 1_024 { guideSamples.removeFirst() }
            guideMotion.accessibilityValue = guideSamples.map {
                $0.map { String(format: "%.3f", Double($0)) }.joined(separator: ",")
            }.joined(separator: ";")
        }

        @objc private func recordFocus(_ notification: Notification) {
            guard let window,
                  let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext,
                  let next = context.nextFocusedItem,
                  let localFrame = NativeFocusRegion.frame(of: next, in: self) else { return }
            let frame = convert(localFrame, to: window)
            focusEvents.append("\(frame.midX),\(frame.midY),\(frame.width),\(frame.height),\(context.focusHeading.rawValue)")
            if focusEvents.count > 128 { focusEvents.removeFirst() }
            focusHistory.accessibilityValue = focusEvents.joined(separator: ";")
        }

        private func sample() {
            guard let window else { return }
            let focused = UIFocusSystem.focusSystem(for: window)?.focusedItem
            var pieces = [
                "keyWindow=\(window.isKeyWindow)",
                "focused=\(focused.map { String(describing: type(of: $0)) } ?? "nil")"
            ]
            func visitGuides(_ view: UIView) {
                for guide in view.layoutGuides.compactMap({ $0 as? UIFocusGuide }) {
                    pieces.append("returnGuide=\(guide.isEnabled):\(view.convert(guide.layoutFrame, to: window)):targets=\(guide.preferredFocusEnvironments.count)")
                    for target in guide.preferredFocusEnvironments {
                        if let frame = NativeFocusRegion.frame(of: target as? any UIFocusItem, in: self) {
                            pieces.append("returnTarget=\(convert(frame, to: window))")
                        }
                    }
                }
                for child in view.subviews { visitGuides(child) }
            }
            if ProcessInfo.processInfo.arguments.contains("--focus-history-fixture") { visitGuides(window) }
            if let focused {
                pieces.append("itemFrame=\(focused.frame)")
                var windowFrame = (focused as? UIView).map { $0.convert($0.bounds, to: window) }
                var environment = focused.parentFocusEnvironment
                for _ in 0..<20 {
                    guard let current = environment else { break }
                    pieces.append("focusParent=\(type(of: current))")
                    if let view = current as? UIView {
                        pieces.append("parentFrame=\(view.convert(view.bounds, to: window))")
                        if windowFrame == nil {
                            windowFrame = view.convert(focused.frame, to: window)
                        }
                    }
                    environment = current.parentFocusEnvironment
                }
                if let windowFrame {
                    pieces.append("focusWindowFrame=\(NSCoder.string(for: windowFrame))")
                }
            }
            if let view = focused as? UIView {
                pieces.append("focusID=\(view.accessibilityIdentifier ?? "-")")
                pieces.append("focusFrame=\(view.convert(view.bounds, to: window))")
            }
            func visit(_ controller: UIViewController) {
                pieces.append(
                    "controller=\(type(of: controller)):alpha=\(controller.viewIfLoaded?.alpha ?? -1)" +
                    ":interaction=\(controller.viewIfLoaded?.isUserInteractionEnabled ?? false)"
                )
                if let search = controller as? UISearchController {
                    pieces.append("searchActive=\(search.isActive)")
                    var view: UIView? = search.view
                    while let current = view {
                        pieces.append(
                            "ancestor=\(type(of: current)):hidden=\(current.isHidden)" +
                            ":alpha=\(current.alpha):interaction=\(current.isUserInteractionEnabled)" +
                            ":frame=\(current.convert(current.bounds, to: window))"
                        )
                        view = current.superview
                    }
                }
                for child in controller.children { visit(child) }
                if let presented = controller.presentedViewController { visit(presented) }
            }
            if let root = window.rootViewController { visit(root) }
            let description = pieces.joined(separator: " | ")
            if report.accessibilityValue != description {
                report.text = "Native focus diagnostics"
                report.accessibilityValue = description
                NSLog("MultiviewFocusDiagnostics %@", description)
            }
        }
    }
}

private struct LiveTVRootFixtureSettings: LiveTVViewSettingsStoring {
    func load() -> LiveTVViewSettings {
        .init(autoPreview: false, hasChosenAutoPreview: true)
    }
    func save(_ settings: LiveTVViewSettings) {}
}

private struct LiveTVRootFixtureLoader: LiveTVSourceLoading {
    func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport {
        let loops = ProcessInfo.processInfo.arguments.contains("--live-root-loop-run")
        let channels = GuideNavigationRecorder.enabled ? (1...32).map {
            let name = loops ? "24/7: Fixture row \($0)" : "Profile row \($0)"
            return LiveTVChannel(id: "row-\($0)", number: $0, name: name, category: "News",
                                   symbol: "tv", accent: 0, source: .iptv, tagline: "",
                                   streamURL: URL(string: "https://example.invalid/row-\($0).m3u8")!)
        } : LiveTVRootFixtureStorage.headingNavigation ? LiveTVRootFixtureStorage.headingChannels
            : MultiviewFixtureCatalog.channels
        return LiveTVPlaylistImport(channels: channels, entryCount: channels.count, skippedEntryCount: 0)
    }

    func loadGuide(
        from url: URL, channels: [LiveTVChannel], now: Date
    ) async throws -> LiveTVGuideImport {
        if GuideNavigationRecorder.enabled {
            let origin = LiveTVGuideClock.windowStart(for: now)
            let slots = -2...26
            let programs = channels.flatMap { channel in
                slots.map { slot in
                    LiveTVProgram(id: "\(channel.id):\(slot)", channelID: channel.id,
                        title: "\(channel.name) slot \(slot)", subtitle: "",
                        start: origin.addingTimeInterval(Double(slot) * 1800),
                        end: origin.addingTimeInterval(Double(slot + 1) * 1800))
                }
            }
            return LiveTVGuideImport(programs: programs, matchedChannelCount: channels.count,
                guideChannelCount: channels.count, programCount: programs.count,
                coverageStart: origin.addingTimeInterval(-3600), coverageEnd: origin.addingTimeInterval(27 * 1800))
        }
        if LiveTVRootFixtureStorage.headingNavigation {
            let origin = LiveTVGuideClock.windowStart(for: now)
            let length = LiveTVRootFixtureStorage.earlyEnd ? LiveTVGuideClock.slot - 300 : LiveTVGuideClock.slot
            let programs = channels.flatMap { channel in
                (-2...24).flatMap { slot in
                    let start = origin.addingTimeInterval(Double(slot) * LiveTVGuideClock.slot)
                    // The source scopes channel and programme ids (hashed), so the title carries a token from the channel's
                    // name ("Row 1" → "row-1") and the start, which the remote test reads off the focused cell's label.
                    let id = "\(channel.name.lowercased().replacingOccurrences(of: " ", with: "-"))@\(Int(start.timeIntervalSince1970))"
                    let main = LiveTVProgram(
                        id: id, channelID: channel.id, title: "\(channel.name) \(id)", subtitle: "",
                        start: start, end: start.addingTimeInterval(length))
                    guard length < LiveTVGuideClock.slot else { return [main] }
                    return [main, LiveTVProgram(
                        id: id + "-update", channelID: channel.id, title: "\(channel.name) Update", subtitle: "",
                        start: main.end, end: start.addingTimeInterval(LiveTVGuideClock.slot))]
                }
            }
            return LiveTVGuideImport(
                programs: programs, matchedChannelCount: channels.count, guideChannelCount: channels.count,
                programCount: programs.count, coverageStart: origin.addingTimeInterval(-2 * LiveTVGuideClock.slot),
                coverageEnd: origin.addingTimeInterval(25 * LiveTVGuideClock.slot))
        }
        if LiveTVRootFixtureStorage.upcoming {
            // The first later programme starts on a half hour at least 25 minutes away; each channel's on-now programme runs to it.
            var base = (now.timeIntervalSince1970 / 1_800).rounded(.up) * 1_800
            if base - now.timeIntervalSince1970 < 1_500 { base += 1_800 }
            let boundary = Date(timeIntervalSince1970: base)
            let start = now.addingTimeInterval(-300)
            let later: [(String, String, TimeInterval, TimeInterval)] = [
                ("evening", "Evening Highlights", 0, 3_600),
                ("late", "Late Night Sports Roundup Extended Edition", 3_600, 5_400),
                ("overnight", "Overnight Replay", 5_400, 9_000)
            ]
            let programs = channels.flatMap { channel in
                [LiveTVProgram(
                    id: "final-\(channel.id)", channelID: channel.id, title: "Championship final",
                    subtitle: "Live coverage", start: start, end: boundary)]
                + later.map { id, title, from, to in
                    LiveTVProgram(
                        id: "\(id)-\(channel.id)", channelID: channel.id, title: title, subtitle: "",
                        start: boundary.addingTimeInterval(from), end: boundary.addingTimeInterval(to))
                }
            }
            return LiveTVGuideImport(
                programs: programs, matchedChannelCount: channels.count, guideChannelCount: channels.count,
                programCount: programs.count, coverageStart: start, coverageEnd: boundary.addingTimeInterval(9_000))
        }
        let start = now.addingTimeInterval(-300)
        let end = now.addingTimeInterval(3_600)
        return LiveTVGuideImport(
            programs: channels.map {
                LiveTVProgram(
                    id: "final-\($0.id)", channelID: $0.id,
                    title: LiveTVRootFixtureStorage.testsInstantGuideEscape
                        ? "\($0.name) Championship final" : "Championship final",
                    subtitle: "Live coverage", start: start, end: end
                )
            },
            matchedChannelCount: channels.count, guideChannelCount: channels.count,
            programCount: channels.count, coverageStart: start, coverageEnd: end
        )
    }
}

@MainActor
private final class MultiviewMotionOutput: UIView {
    private let accessibilityProbe = AccessibilityProbe()
    private let labelProbe = LabelProbe()
    var probeIdentifier: String? {
        get { accessibilityProbe.accessibilityIdentifier }
        set { accessibilityProbe.accessibilityIdentifier = newValue }
    }

    private final class AccessibilityProbe: UIView {
        weak var output: UIView?
        override var accessibilityFrame: CGRect {
            get {
                guard let output, output.window != nil else { return .zero }
                return UIAccessibility.convertToScreenCoordinates(output.bounds, in: output)
            }

            set {}
        }
    }

    func exposeLabel(_ label: UILabel, identifier: String) {
        labelProbe.source = label
        labelProbe.accessibilityIdentifier = identifier
    }

    private final class LabelProbe: UILabel {
        weak var source: UILabel?
        override var accessibilityValue: String? {
            get { source?.accessibilityValue }
            set {}
        }
        override var accessibilityLabel: String? {
            get { source?.text }
            set {}
        }
        override var accessibilityFrame: CGRect {
            get {
                guard let source, source.window != nil else { return .zero }
                return UIAccessibility.convertToScreenCoordinates(source.bounds, in: source)
            }
            set {}
        }
    }

    private var widths: [CGFloat] = []
    private var frames: [[CGFloat]] = []
    private var displayLink: CADisplayLink?
    var motionFrames: String {
        frames.map { $0.map { String(format: "%.3f", Double($0)) }.joined(separator: ",") }
            .joined(separator: ";")
    }

    @MainActor private final class Clock: NSObject {
        weak var output: MultiviewMotionOutput?
        init(_ output: MultiviewMotionOutput) { self.output = output }
        @objc func sample(_ link: CADisplayLink) {
            guard let output else { link.invalidate(); return }
            output.sample()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        accessibilityProbe.removeFromSuperview()
        labelProbe.removeFromSuperview()
        if let window {
            accessibilityProbe.output = self
            accessibilityProbe.frame = window.bounds
            accessibilityProbe.isAccessibilityElement = true
            accessibilityProbe.isUserInteractionEnabled = false
            window.addSubview(accessibilityProbe)
            labelProbe.frame = window.bounds
            labelProbe.isAccessibilityElement = true
            labelProbe.isUserInteractionEnabled = false
            window.addSubview(labelProbe)
        }
        displayLink?.invalidate()
        displayLink = nil
        guard window != nil, ProcessInfo.processInfo.arguments.contains("--motion-fixture") else { return }
        let link = CADisplayLink(target: Clock(self), selector: #selector(Clock.sample(_:)))
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    private func sample() {
        guard let window, let presented = layer.presentation() else { return }
        var ancestorLayer: CALayer? = presented
        while let current = ancestorLayer, current.model() !== window.layer {
            ancestorLayer = current.superlayer
        }
        guard ancestorLayer != nil else { return }
        let frame = presented.convert(presented.bounds, to: window.layer.presentation() ?? window.layer)
        var opacity: CGFloat = 1
        var ancestor: CALayer? = presented
        while let current = ancestor {
            opacity *= current.isHidden ? 0 : CGFloat(current.opacity)
            ancestor = current.superlayer
        }
        let value = [frame.minX, frame.minY, frame.width, frame.height, opacity]
        guard frames.last != value else { return }
        frames.append(value)
        if frames.count > 1_024 { frames.removeFirst() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard ProcessInfo.processInfo.arguments.contains("--motion-fixture"),
              widths.last != bounds.width else { return }
        widths.append(bounds.width)
        accessibilityValue = widths.map { String(format: "%.2f", Double($0)) }.joined(separator: ",")
    }
}

@MainActor
private final class MultiviewFixtureEngine: LiveChannelEngine {
    let number: Int
    private let output = MultiviewMotionOutput()
    var motionWidths: String { output.accessibilityValue ?? "" }
    var motionFrames: String { output.motionFrames }
    private let label = UILabel()
    var status: VideoEngineStatus = .ready
    var hasPresentedVideoFrame: Bool { liveSnapshot.firstFrameReady }
    private lazy var previewFrame: CVPixelBuffer = {
        var buffer: CVPixelBuffer?
        let result = CVPixelBufferCreate(kCFAllocatorDefault, 24, 14, kCVPixelFormatType_32BGRA, nil, &buffer)
        precondition(result == kCVReturnSuccess && buffer != nil)
        let frame = buffer!
        CVPixelBufferLockBaseAddress(frame, [])
        defer { CVPixelBufferUnlockBaseAddress(frame, []) }
        let bytes = CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(frame)
        for y in 0..<14 {
            for x in 0..<24 {
                let offset = y * stride + x * 4
                bytes[offset] = 220
                bytes[offset + 1] = number == 1 ? 40 : 200
                bytes[offset + 2] = 10
                bytes[offset + 3] = 255
            }
        }
        return frame
    }()
    func previewVideoFrame() -> CVPixelBuffer? {
        ProcessInfo.processInfo.arguments.contains("--audio-glow-fixture") ? previewFrame : nil
    }
    var isPaused = false
    var currentTime: TimeInterval { 0 }
    var duration: TimeInterval { 0 }
    var furthestObservedPosition: TimeInterval { 0 }
    var audioTracks: [MediaTrack] = []
    var subtitleTracks: [MediaTrack] = []
    var onProgress: (@MainActor () -> Void)?
    var onFailure: (@MainActor (AppError) -> Void)?
    var onEnded: (@MainActor () -> Void)?
    var onTracksChanged: (@MainActor () -> Void)?
    var onProbedSourceFactsChanged: (@MainActor (EngineProbedSourceFacts) -> Void)?
    var onSubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onSecondarySubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onLiveSourceReset: (@MainActor () -> Void)?
    var supportsConcurrentPlayback: Bool { true }
    var capabilities: PlayerEngineCapabilities { [.videoZoom] }
    var probedSourceFacts: EngineProbedSourceFacts? {
        .init(range: .sdr, videoWidth: 1920, videoHeight: 1080)
    }
    var loads = 0
    var stops = 0
    var audible = false
    var audioActivations = 0
    var liveSnapshot = LiveChannelEngineSnapshot(
        phase: .playing, firstFrameReady: true, position: 100,
        bufferedPosition: 110, seekableRange: 90...110,
        behindLiveSeconds: 0, route: .nativeHLS
    )

    init(number: Int) {
        self.number = number
        if number > 1, ProcessInfo.processInfo.arguments.contains("--loading-multiview-fixture") {
            liveSnapshot.firstFrameReady = false
            liveSnapshot.phase = .loading
        }
        if ProcessInfo.processInfo.arguments.contains("--visual-focus-fixture") {
            audioTracks = [
                MediaTrack(id: 1, kind: .audio, displayTitle: "English", language: "eng"),
                MediaTrack(id: 2, kind: .audio, displayTitle: "French", language: "fra")
            ]
            subtitleTracks = [MediaTrack(id: 3, kind: .subtitle, displayTitle: "English", language: "eng")]
        }
        output.backgroundColor = number == 1 ? .systemBlue : .systemTeal
        output.probeIdentifier = "multiview-fixture-video-\(number)"
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: .headline)
        output.exposeLabel(label, identifier: "multiview-fixture-player-\(number)")
        label.translatesAutoresizingMaskIntoConstraints = false
        output.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: output.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: output.centerYAnchor)
        ])
    }

    func configureLiveOutput(_ policy: LiveChannelOutputPolicy) {
        if policy.isAudible, !audible { audioActivations += 1 }
        audible = policy.isAudible
        label.accessibilityValue = String(audioActivations)
    }
    func presentFirstFrame() {
        liveSnapshot.firstFrameReady = true
        liveSnapshot.phase = .playing
        onProgress?()
    }
    func loadLive(url: URL, httpHeaders: [String: String]) async {
        loads += 1
        status = .ready
        label.text = "Engine \(number) loads \(loads)"
        onProgress?()
    }
    func load(request: PlaybackRequest, startPosition: TimeInterval) async {
        preconditionFailure("The live fixture must not load VOD")
    }
    func play() { isPaused = false; liveSnapshot.phase = .playing }
    func pause() { isPaused = true; liveSnapshot.phase = .paused }
    func stop() { stops += 1; status = .idle }
    func seek(to seconds: TimeInterval) async {}
    func seekToLiveEdge() async {}
    func selectAudioTrack(_ track: MediaTrack?) {}
    func selectSubtitleTrack(_ track: MediaTrack?) {}
    func makeVideoOutputView() -> UIView { output }
}

/// In-memory timeline; snapshots are written between test phases, not per input/frame.
private struct GuideNavigationRecorder: UIViewRepresentable {
    nonisolated static var enabled: Bool {
        ProcessInfo.processInfo.environment["PLOZZ_GUIDE_PROFILE_DIR"] != nil
    }

    func makeUIView(context: Context) -> Recorder { Recorder() }
    func updateUIView(_ view: Recorder, context: Context) {}

    @MainActor
    final class Recorder: UIView {
        static weak var active: Recorder?
        private static let intercept: Void = {
            let original = class_getInstanceMethod(UIApplication.self, #selector(UIApplication.sendEvent(_:)))!
            let observed = class_getInstanceMethod(UIApplication.self, #selector(UIApplication.guideProfileSendEvent(_:)))!
            method_exchangeImplementations(original, observed)
        }()
        private let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PLOZZ_GUIDE_PROFILE_DIR"]!)
        private let signposts = OSLog(subsystem: "com.thatcube.Plozz.GuideProfile", category: .pointsOfInterest)
        private let markTrace = ProcessInfo.processInfo.environment["PLOZZ_GUIDE_PROFILE_TRACE"] == "1"
        private weak var collection: UICollectionView?
        private var link: CADisplayLink?
        private var pending: [String] = []
        private var checkpointTimer: DispatchSourceTimer?
        private static let fixtureIDs: [String: String] = {
            func digest(_ value: String) -> String {
                SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
            }
            var ids: [String: String] = [:]
            for n in 1...32 {
                let row = "row-\(n)"
                let scoped = "iptv-source-" + digest("fixture\u{1F}" + row)
                ids[scoped] = row
                ids[LiveTVProgram.loopID(channelID: scoped)] = "\(row):loop"
                for slot in -2...26 {
                    ids["iptv-program-" + digest("fixture\u{1F}\(scoped):\(slot)")] = "\(row):\(slot)"
                }
            }
            return ids
        }()
        private var target = "-"
        private var lastNativeObject: ObjectIdentifier?
        private var nativeSequence = 0
        private var inputSequence = 0
        private var observedFrame = -1

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            link?.invalidate()
            link = nil
            checkpointTimer?.cancel()
            checkpointTimer = nil
            NotificationCenter.default.removeObserver(self)
            guard window != nil else { return }
            Self.active = self
            _ = Self.intercept
            #if DEBUG
            GuideNavigationProfileHook.focus = { [weak self] focus in self?.focused(focus) }
            GuideNavigationProfileHook.verticalRoute = { [weak self] route in
                guard let self else { return }
                self.eventLine("vertical-route", "\(self.inputSequence)\t\(route)")
            }
            #endif
            NotificationCenter.default.addObserver(self, selector: #selector(native(_:)),
                name: UIFocusSystem.didUpdateNotification, object: nil)
            let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
            self.link = link
            link.add(to: .main, forMode: .common)
            let requestURL = dir.appendingPathComponent("checkpoint-request")
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            var lastRequest = ""
            timer.schedule(deadline: .now(), repeating: .milliseconds(80), leeway: .milliseconds(25))
            timer.setEventHandler { [weak self] in
                guard let token = try? String(contentsOf: requestURL, encoding: .utf8),
                      token != lastRequest else { return }
                lastRequest = token
                DispatchQueue.main.async { self?.checkpoint(token) }
            }
            checkpointTimer = timer
            timer.resume()
            try? "\(getpid())\t\(CACurrentMediaTime())\n".write(to: dir.appendingPathComponent("app-pid"), atomically: true, encoding: .utf8)
        }

        func presses(_ event: UIEvent) {
            guard let event = event as? UIPressesEvent else { return }
            for press in event.allPresses where press.type.rawValue <= UIPress.PressType.rightArrow.rawValue {
                if press.phase == .began { inputSequence += 1 }
                let name = ["up", "down", "left", "right"][press.type.rawValue]
                eventLine("press", "\(inputSequence)\t\(name)\t\(press.phase.rawValue)\t\(press.timestamp)")
                if markTrace { os_signpost(.event, log: signposts, name: "GuideInput", "%{public}d %{public}@ %{public}d", inputSequence, name, press.phase.rawValue) }
            }
        }

        private func focused(_ focus: LiveTVGuideFocusTarget) {
            let rawID: String
            switch focus {
            case .channel(let row, _):
                rawID = row
                target = "\(Self.fixtureIDs[row] ?? row):station"
            case .channelContent(let row, _, _):
                rawID = row
                target = "\(Self.fixtureIDs[row] ?? row):gap"
            case .program(_, let program, _):
                rawID = program
                target = Self.fixtureIDs[program] ?? program
            }
            eventLine("guide", "\(inputSequence)\t\(nativeSequence)\t\(target)\t\(rawID)")
        }

        @objc private func native(_ note: Notification) {
            guard let window, let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext,
                  let item = context.nextFocusedItem else { return }
            nativeSequence += 1
            lastNativeObject = ObjectIdentifier(item)
            let bounds = focusBounds(item, in: window)
            let owner = collection.map { list in itemChain(item).contains { $0 === list } }
            eventLine("native", "\(inputSequence)\t\(nativeSequence)\t\(context.focusHeading.rawValue)\t\(type(of: item))\t\(owner == true ? "guide" : "other")\t\(bounds.midX)\t\(bounds.midY)")
            if markTrace { os_signpost(.event, log: signposts, name: "GuideNativeFocus", "%{public}d %{public}d", inputSequence, nativeSequence) }
        }

        private func focusBounds(_ item: any UIFocusItem, in window: UIWindow) -> CGRect {
            guard let root = window.rootViewController?.viewIfLoaded,
                  let rect = NativeFocusRegion.frame(of: item, in: root) else { return .zero }
            return root.convert(rect, to: window)
        }

        private func itemChain(_ item: any UIFocusItem) -> [any UIFocusEnvironment] {
            var environment: (any UIFocusEnvironment)? = item
            var chain: [any UIFocusEnvironment] = []
            while let current = environment, chain.count < 24 {
                chain.append(current)
                environment = current.parentFocusEnvironment
            }
            return chain
        }

        @objc private func frame(_ link: CADisplayLink) {
            guard let window else { return }
            if collection?.window !== window {
                func find(_ view: UIView) -> UICollectionView? {
                    if let list = view as? UICollectionView,
                       list.collectionViewLayout is LiveTVGuideCollectionLayout { return list }
                    return view.subviews.lazy.compactMap(find).first
                }
                collection = find(window)
            }
            if let list = collection, let item = UIFocusSystem.focusSystem(for: window)?.focusedItem {
                let chain = itemChain(item)
                let inside = chain.contains { $0 === list }
                let scroll = chain.lazy.compactMap { $0 as? UIScrollView }.first { $0 !== list }
                let y = (list.layer.presentation() ?? list.layer).bounds.minY
                let x = scroll.map { ($0.layer.presentation() ?? $0.layer).bounds.minX } ?? -1
                let first = list.indexPathsForVisibleItems.map(\.item).min() ?? -1
                let bounds = focusBounds(item, in: window).offsetBy(
                    dx: scroll.map { $0.bounds.minX - x } ?? 0,
                    dy: inside ? list.bounds.minY - y : 0)
                let clip = list.convert(list.bounds, to: window).intersection(window.bounds)
                let hClip = scroll.map { $0.convert($0.bounds, to: window).intersection(clip) } ?? clip
                let visible = !(inside ? hClip : window.bounds).intersection(bounds).isEmpty && !bounds.isEmpty
                let same = ObjectIdentifier(item) == lastNativeObject
                // The last field is the guide's own horizontal (timeline) offset.
                let timeline = (list.layer.presentation() ?? list.layer).bounds.minX
                eventLine("frame", "\(link.timestamp)\t\(link.targetTimestamp)\t\(inputSequence)\t\(nativeSequence)\t\(inside ? target : "other")\t\(visible && same ? 1 : 0)\t\(x)\t\(y)\t\(first)\t\(timeline)")
                if markTrace, visible, same, observedFrame != nativeSequence {
                    observedFrame = nativeSequence
                    os_signpost(.event, log: signposts, name: "GuideVisibleFrame", "%{public}d %{public}d", inputSequence, nativeSequence)
                }
            }
        }

        private func eventLine(_ kind: String, _ payload: String) {
            pending.append("\(kind)\t\(CACurrentMediaTime())\t\(payload)\n")
        }

        private func checkpoint(_ token: String) {
            let batch = pending.joined()
            pending.removeAll(keepingCapacity: true)
            let root = dir
            DispatchQueue.global(qos: .utility).async {
                try? batch.write(to: root.appendingPathComponent("app-\(token).tsv"), atomically: true, encoding: .utf8)
            }
        }
    }
}

/// `--glass-pages-fixture`: what the guide's pages leave behind them, read by `LiveTVGlassPagesRemoteTests`.
///
/// `glass-pages-guide` is the guide list's identity, scroll offset, row count and drawn opacity (its presentation layer and every
/// ancestor), so a test can tell a hidden guide from a rebuilt one. `glass-pages-timing` holds, per Select or Menu press, the time
/// from the press (`UIPress.timestamp`) to the first display frame at which native focus had moved (`focus`) and at which the guide
/// was drawn again after being hidden (`guide`), in milliseconds; `-` when it did not happen within three seconds.
private struct GlassPagesProbe: UIViewRepresentable {
    static let enabled = ProcessInfo.processInfo.arguments.contains("--glass-pages-fixture")

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {}
    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.stop() }

    @MainActor
    final class Probe: UIView {
        static weak var active: Probe?
        private static let intercept: Void = {
            let original = class_getInstanceMethod(UIApplication.self, #selector(UIApplication.sendEvent(_:)))!
            let observed = class_getInstanceMethod(UIApplication.self, #selector(UIApplication.glassPagesSendEvent(_:)))!
            method_exchangeImplementations(original, observed)
        }()

        private struct Measurement {
            let sequence: Int
            let kind: String
            let pressedAt: TimeInterval
            let focusAtPress: ObjectIdentifier?
            let guideHiddenAtPress: Bool
            var focus: Double?
            var guide: Double?
            var entry: String {
                let format = { (value: Double?) in value.map { String(format: "%.1f", $0) } ?? "-" }
                return "\(sequence):\(kind):focus=\(format(focus)):guide=\(format(guide))"
            }
        }

        private let guideLabel = UILabel()
        private let timingLabel = UILabel()
        private weak var guide: UICollectionView?
        private var link: CADisplayLink?
        private var pending: Measurement?
        private var finished: [String] = []
        private var sequence = 0

        private final class Clock: NSObject {
            weak var probe: Probe?
            init(_ probe: Probe) { self.probe = probe }
            @objc func tick(_ link: CADisplayLink) {
                guard let probe else { link.invalidate(); return }
                MainActor.assumeIsolated { probe.tick(link) }
            }
        }

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            for (label, identifier) in [(guideLabel, "glass-pages-guide"), (timingLabel, "glass-pages-timing")] {
                label.accessibilityIdentifier = identifier
                label.text = identifier
                label.textColor = .clear
                label.isUserInteractionEnabled = false
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            stop()
            guard let window else { return }
            Self.active = self
            _ = Self.intercept
            // Two points in the corner, transparent: readable by the test, invisible in its screenshots.
            guideLabel.frame = CGRect(x: 0, y: 0, width: 2, height: 2)
            timingLabel.frame = CGRect(x: 2, y: 0, width: 2, height: 2)
            window.addSubview(guideLabel)
            window.addSubview(timingLabel)
            let link = CADisplayLink(target: Clock(self), selector: #selector(Clock.tick(_:)))
            self.link = link
            link.add(to: .main, forMode: .common)
        }

        func stop() {
            link?.invalidate()
            link = nil
            guideLabel.removeFromSuperview()
            timingLabel.removeFromSuperview()
        }

        func presses(_ event: UIEvent) {
            guard let event = event as? UIPressesEvent, let window else { return }
            for press in event.allPresses where press.phase == .began && (press.type == .select || press.type == .menu) {
                finish()
                sequence += 1
                pending = Measurement(
                    sequence: sequence, kind: press.type == .select ? "select" : "menu", pressedAt: press.timestamp,
                    focusAtPress: UIFocusSystem.focusSystem(for: window)?.focusedItem.map(ObjectIdentifier.init),
                    guideHiddenAtPress: guideState(in: window).opacity < 0.99)
            }
        }

        private func finish() {
            guard let pending else { return }
            finished.append(pending.entry)
            self.pending = nil
            timingLabel.accessibilityValue = finished.joined(separator: ";")
        }

        private func guideState(in window: UIWindow) -> (list: UICollectionView?, opacity: Float) {
            if guide?.window !== window {
                func find(_ view: UIView) -> UICollectionView? {
                    if let list = view as? UICollectionView,
                       list.collectionViewLayout is LiveTVGuideCollectionLayout { return list }
                    return view.subviews.lazy.compactMap(find).first
                }
                guide = find(window)
            }
            guard let guide else { return (nil, 0) }
            var opacity: Float = 1
            var layer: CALayer? = guide.layer.presentation() ?? guide.layer
            while let current = layer {
                opacity *= current.isHidden ? 0 : current.opacity
                layer = current.superlayer
            }
            return (guide, opacity)
        }

        fileprivate func tick(_ link: CADisplayLink) {
            guard let window else { return }
            let state = guideState(in: window)
            let guideValue = state.list.map { list in
                "list=\(UInt(bitPattern: ObjectIdentifier(list).hashValue)) offset=\(Int(list.contentOffset.x)),\(Int(list.contentOffset.y))"
                    + " rows=\(list.numberOfSections > 0 ? list.numberOfItems(inSection: 0) : 0)"
                    + " opacity=\(String(format: "%.2f", state.opacity))"
            } ?? "list=none"
            if guideLabel.accessibilityValue != guideValue { guideLabel.accessibilityValue = guideValue }
            guard var measurement = pending else { return }
            let elapsed = (link.timestamp - measurement.pressedAt) * 1_000
            if measurement.focus == nil,
               UIFocusSystem.focusSystem(for: window)?.focusedItem.map(ObjectIdentifier.init) != measurement.focusAtPress {
                measurement.focus = elapsed
            }
            if measurement.guide == nil, measurement.guideHiddenAtPress, state.opacity >= 0.99 { measurement.guide = elapsed }
            pending = measurement
            if elapsed > 3_000 { finish() }
            timingLabel.accessibilityValue = (finished + [measurement.entry]).joined(separator: ";")
        }
    }
}

private extension UIApplication {
    @objc func glassPagesSendEvent(_ event: UIEvent) {
        GlassPagesProbe.Probe.active?.presses(event)
        glassPagesSendEvent(event) // The original implementation after the fixture-only exchange.
    }

    @objc func guideProfileSendEvent(_ event: UIEvent) {
        GuideNavigationRecorder.Recorder.active?.presses(event)
        guideProfileSendEvent(event) // The original implementation after the fixture-only exchange.
    }
}
