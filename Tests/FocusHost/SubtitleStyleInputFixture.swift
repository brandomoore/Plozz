import AVFoundation
import CoreModels
import CoreUI
import SwiftUI
import UIKit
@testable import AppShell
@testable import FeaturePlayback

struct SubtitleStyleInputFixture: View {
    @State private var model = PlayerControlsModel()
    @State private var engine = SubtitleInputFixtureEngine()
    @State private var subtitles = LiveSubtitleModel()
    @State private var playerPresented = false
    @State private var navigationOpenAttempts = 0
    @State private var playPauseCommands = 0

    init() {
        let model = PlayerControlsModel()
        model.controlsVisible = true
        model.duration = 7200
        model.engineCapabilities = []
        if ProcessInfo.processInfo.arguments.contains("--playback-options") {
            model.engineCapabilities = [.videoZoom, .playbackSpeed]
            model.playbackSpeed = 1.5
        }
        if ProcessInfo.processInfo.arguments.contains("--sync-controls") {
            model.engineCapabilities = [.audioDelay, .subtitleDelay]
            model.audioOptions = [
                PlayerTrackOption(id: 0, title: Text("Stereo"), isSelected: true),
                PlayerTrackOption(id: 1, title: Text("Surround"), isSelected: false)
            ]
            model.subtitleDelayAdjustable = true
            model.audioDelaySeconds = 0.2
            model.subtitleDelaySeconds = 0.2
        }
        model.subtitleOptions = [PlayerTrackOption(id: PlayerTrackOption.offID, title: Text("Off"), isSelected: true)]
        if ProcessInfo.processInfo.arguments.contains("--long-subtitle-list") {
            model.subtitleOptions += (1...31).map {
                PlayerTrackOption(id: $0, title: Text(verbatim: "Subtitle \($0)"), isSelected: false)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--marquee-tracks") {
            let first = "English - Original Surround - Studio Commentary - FINAL MIX"
            let second = "Russian - Professional Dubbing - Studio Commentary - SECOND MIX"
            model.audioOptions = [
                .init(id: 1, title: Text(verbatim: first), isSelected: true),
                .init(id: 2, title: Text(verbatim: second), isSelected: false)
            ]
            model.subtitleDownload.canSearch = true
            model.subtitleDownload.state = .results([
                .init(id: "first", name: first.replacingOccurrences(of: "Original", with: "Extended Edition - Original"),
                      providerName: "First archive"),
                .init(id: "second", name: second.replacingOccurrences(of: "Professional", with: "Extended Edition - Professional"),
                      providerName: "Second archive")
            ] + (3...16).map { index in
                .init(id: "\(index)", name: "Release \(index) - Original Surround - Extended Edition - Director Commentary")
            })
        }
        if ToolbarFootageView.requested {
            model.title = "Big Buck Bunny"
            model.duration = 596
            model.currentSeconds = 214
            model.bufferedSeconds = 265
            model.playbackSpeed = 1
            model.upscaling.isAvailable = true
            model.audioOptions = [
                .init(id: 1, title: Text("English · Stereo"), isSelected: true),
                .init(id: 2, title: Text("Commentary"), isSelected: false)
            ]
            model.subtitleOptions.append(.init(id: 3, title: Text("English"), isSelected: false))
        }
        model.subtitleStyle = .default
        if ProcessInfo.processInfo.arguments.contains("--minimum-text-size") {
            model.subtitleStyle.fontScale = Double(SubtitleStyle.fontScalePercentages.first!) / 100
        } else if ProcessInfo.processInfo.arguments.contains("--maximum-text-size") {
            model.subtitleStyle.fontScale = Double(SubtitleStyle.fontScalePercentages.last!) / 100
        }
        _model = State(initialValue: model)
        if !ProcessInfo.processInfo.arguments.contains("--production-player-input") {
            PlayerScreenshotHook.pendingPanel = .subtitleStyle
        }
    }

    var body: some View {
        Group {
            if ProcessInfo.processInfo.arguments.contains("--production-player-input") {
                Color.black
                    .fullScreenCover(isPresented: $playerPresented) {
                        if ToolbarFootageView.requested { playerContent.ignoresSafeArea() }
                        else { playerContent }
                    }
                    .task { playerPresented = true }
            } else {
                playerContent
            }
        }
        .background {
            NavigationRailEdgeCatcher(
                onOpenNavigation: { navigationOpenAttempts += 1 },
                onLeaveNavigation: {},
                railHasFocus: false, isEnabled: true
            )
            .frame(width: 0, height: 0)
        }
    }

    private var playerContent: some View {
        Group {
            if ProcessInfo.processInfo.arguments.contains("--production-player-input") {
                CustomPlayerContainer(
                    engine: engine,
                    model: model, subtitleModel: subtitles,
                    actions: PlayerActions(
                        togglePlayPause: { playPauseCommands += 1 },
                        selectSubtitle: { id in
                            model.subtitleOptions = model.subtitleOptions.map { option in
                                var updated = option
                                updated.isSelected = option.id == id
                                return updated
                            }
                        },
                        setPlaybackSpeed: { model.playbackSpeed = $0 },
                        setAudioDelay: { model.audioDelaySeconds = $0 },
                        setSubtitleDelay: { model.subtitleDelaySeconds = $0 },
                        setSubtitleStyle: { model.subtitleStyle = $0 }
                    ),
                    scrubPreview: nil, authenticatedHTTPResolver: nil,
                    themePalette: ThemePaletteBox(
                        makeControls: { model, actions, exit in
                            AnyView(PlayerControls(model: model, palette: .dark, actions: actions, onExitToSurface: exit))
                        },
                        makeSkipButton: { _, _, _, _ in AnyView(EmptyView()) },
                        makeUpNextCard: { _, _, _, _ in AnyView(EmptyView()) }
                    )
                )
            } else {
                PlayerControls(
                    model: model, palette: .dark,
                    actions: PlayerOptionsActions(setSubtitleStyle: { model.subtitleStyle = $0 }),
                    onExitToSurface: {}
                )
            }
        }
        .background(.black)
        .overlay(alignment: .leading) {
            if ProcessInfo.processInfo.arguments.contains("--nearby-back") {
                Button("Nearby Back") {}
                    .offset(y: -150)
            }
        }

        .overlay(alignment: .topLeading) {
            VStack {
                Text(verbatim: String(Int((model.subtitleStyle.fontScale * 100).rounded())))
                    .accessibilityIdentifier("subtitle-text-size-value")
                Text(verbatim: String(navigationOpenAttempts))
                    .accessibilityIdentifier("subtitle-navigation-open-attempts")
                if ProcessInfo.processInfo.arguments.contains("--sync-controls") {
                    Text(verbatim: String(Int(((model.audioSyncAdjustment.value ?? model.audioDelaySeconds) * 1000).rounded())))
                        .accessibilityIdentifier("audio-sync-milliseconds")
                    Text(verbatim: String(Int((model.subtitleDelaySeconds * 1000).rounded())))
                        .accessibilityIdentifier("subtitle-sync-milliseconds")
                }
                if ProcessInfo.processInfo.arguments.contains("--playback-options") {
                    Text(verbatim: String(describing: model.videoZoom.settings.mode))
                        .accessibilityIdentifier("player-zoom-mode")
                    Text(verbatim: String(model.videoZoom.settings.customPercent))
                        .accessibilityIdentifier("player-zoom-percent")
                    Text(verbatim: String(model.isPanelOpen))
                        .accessibilityIdentifier("player-options-panel-open")
                    Text(verbatim: String(playPauseCommands))
                        .accessibilityIdentifier("player-options-play-pause")
                    Text(verbatim: String(model.playbackSpeed))
                        .accessibilityIdentifier("player-options-speed")
                }
            }
            .allowsHitTesting(false)
            .opacity(ToolbarFootageView.requested ? 0 : 1)
        }
    }
}

@MainActor
private final class SubtitleInputFixtureEngine: VideoEngine {
    var status: VideoEngineStatus = .ready
    var isPaused = true
    var currentTime: TimeInterval = ToolbarFootageView.requested ? 214 : 0
    var duration: TimeInterval = ToolbarFootageView.requested ? 596 : 7200
    var furthestObservedPosition: TimeInterval = 0
    var audioTracks: [MediaTrack] = []
    var subtitleTracks: [MediaTrack] = []
    var onProgress: (@MainActor () -> Void)?
    var onFailure: (@MainActor (AppError) -> Void)?
    var onEnded: (@MainActor () -> Void)?
    var onTracksChanged: (@MainActor () -> Void)?
    var onSubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onSecondarySubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onProbedSourceFactsChanged: (@MainActor (EngineProbedSourceFacts) -> Void)?

    func load(request: PlaybackRequest, startPosition: TimeInterval) async {}
    func play() { isPaused = false }
    func pause() { isPaused = true }
    func seek(to seconds: TimeInterval) async { currentTime = seconds }
    func stop() { status = .idle }
    func selectAudioTrack(_ track: MediaTrack?) {}
    func selectSubtitleTrack(_ track: MediaTrack?) {}
    func makeVideoOutputView() -> UIView {
        ToolbarFootageView.requested ? ToolbarFootageView(name: "toolbar-movie") : UIView()
    }
}

/// Optional local, licensed clip for the TV transport review fixture. Media is not bundled.
@MainActor
final class ToolbarFootageView: UIView {
    static var requested: Bool { ProcessInfo.processInfo.arguments.contains("--toolbar-footage") }
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private let queue = AVQueuePlayer()
    private var looper: AVPlayerLooper?

    init(name: String, paused: Bool = false) {
        super.init(frame: .zero)
        let url = URL.documentsDirectory.appendingPathComponent("\(name).mp4")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        queue.isMuted = true
        let layer = self.layer as! AVPlayerLayer
        layer.player = queue
        layer.videoGravity = .resizeAspect
        looper = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(url: url))
        if paused {
            queue.seek(to: CMTime(seconds: 0.4, preferredTimescale: 600),
                       toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            queue.play()
        }
    }

    required init?(coder: NSCoder) { nil }
}
