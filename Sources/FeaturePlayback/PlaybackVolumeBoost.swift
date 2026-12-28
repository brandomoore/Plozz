import AVFoundation
import CoreModels
import CoreNetworking
import Observation

/// Profile preference and spatial consent are shared by both players. The output, not the
/// requested level, determines the checkmark: a native output may still be prerolling.
@MainActor @Observable
public final class PlaybackVolumeBoost {
    public enum Route: Equatable {
        case unavailable, ordinary, spatial(Int)

        public var capabilities: PlayerEngineCapabilities {
            switch self {
            case .unavailable: []
            case .ordinary: .volumeBoost
            case .spatial: [.volumeBoost, .surroundVolumeBoost]
            }
        }
    }

    public private(set) var applied: PlayerVolumeBoost = .off
    public private(set) var prompt: SpatialBoostPrompt?
    private let preferences: PlaybackPreferencesStore?
    private var sessionLevel: PlayerVolumeBoost = .off
    private var sessionDecision: Bool?
    private var explicit: SpatialBoostPrompt?
    private var lastRoute: Route = .unavailable

    public init(preferences: PlaybackPreferencesStore?) { self.preferences = preferences }

    public func reset() {
        applied = .off
        prompt = nil
        explicit = nil
        sessionLevel = .off
        lastRoute = .unavailable
    }

    private var decision: Bool? { preferences?.volumeBoostForSpatialAudio ?? sessionDecision }

    private func decide(_ value: Bool) {
        sessionDecision = value
        preferences?.volumeBoostForSpatialAudio = value
    }

    private func save(_ level: PlayerVolumeBoost) {
        sessionLevel = level
        preferences?.saveVolumeBoost(level)
    }

    public func select(_ level: PlayerVolumeBoost, replacingSpatial: Bool, route: Route,
                       apply: (PlayerVolumeBoost, Bool) -> Bool) {
        switch route {
        case .unavailable: return
        case .ordinary where !replacingSpatial:
            if apply(level, false) { save(level) }
        case .spatial(let id) where replacingSpatial:
            if level == .off {
                decide(false)
                explicit = nil
            } else if decision != true {
                explicit = SpatialBoostPrompt(trackID: id, level: level)
            } else if apply(level, true) { save(level) }
        default: return
        }
    }

    public func resolve(_ presented: SpatialBoostPrompt, keepOn: Bool, route: Route) {
        guard prompt == presented, route == .spatial(presented.trackID) else { return }
        decide(keepOn)
        if keepOn { save(presented.level) }
        explicit = nil
    }

    public func refresh(route: Route, apply: (PlayerVolumeBoost, Bool) -> Bool, amplitude: () -> Float?) -> Bool {
        let level = preferences?.loadVolumeBoost() ?? sessionLevel
        let oldPrompt = prompt
        var next: (Int, PlayerVolumeBoost)?
        if case .spatial(let id) = route {
            if explicit?.trackID != id { explicit = nil }
            if decision == true {
                _ = apply(level, true)
            } else {
                _ = apply(.off, false)
                if let explicit { next = (id, explicit.level) }
                else if decision == nil, level != .off { next = (id, level) }
            }
        } else {
            explicit = nil
            _ = apply(route == .ordinary ? level : .off, false)
        }
        if let (id, level) = next {
            if prompt?.trackID != id || prompt?.level != level { prompt = SpatialBoostPrompt(trackID: id, level: level) }
        } else { prompt = nil }
        let actual = amplitude()
        let current = PlayerVolumeBoost.allCases.first { $0.amplitude == actual } ?? .off
        let changed = route != lastRoute || applied != current || oldPrompt != prompt
        lastRoute = route
        applied = current
        return changed
    }
}

@MainActor
public protocol NativePlaybackGainOutput: AnyObject, Sendable {
    var trackID: Int { get }
    var requiresSpatialChoice: Bool { get }
    var refused: Bool { get }
    var appliedAmplitude: Float? { get }
    var onChange: (@MainActor () -> Void)? { get set }
    func set(_ level: Float, replacingSpatialAudio: Bool) -> Bool
    func suspendForSelection() -> Bool
    func adoptSelection(from next: any NativePlaybackGainOutput) -> Bool
    func stop()
}

public typealias NativePlaybackGainReader = @MainActor (AVPlayer, AVPlayerItem, Bool, AVAssetTrack?) async throws -> (any NativePlaybackGainOutput)?

public enum NativeGainAssetSource {
    case playlist(URL)
    case subtitleWrapper(AVURLAsset, progressive: URL)
    case repairedPlaylist(AVURLAsset, origin: URL, playlist: Data, initializationURL: URL, initialization: Data)
}

/// One binding per playing item, including audio-only players with no video surface.
@MainActor
public final class NativePlaybackGainSession {
    private weak var player: AVPlayer?
    private weak var item: AVPlayerItem?
    private var output: (any NativePlaybackGainOutput)?
    private var suspended: (any NativePlaybackGainOutput)?
    private var read: Task<Void, Never>?
    private var observers: [NSKeyValueObservation] = []
    private nonisolated(unsafe) var selection: NSObjectProtocol?
    private var progressiveChoices: NativeAudioSelection?
    private var checkedProgressiveChoices = false

    public init() {}

    public var route: PlaybackVolumeBoost.Route {
        guard let output, !output.refused, player?.isExternalPlaybackActive == false else { return .unavailable }
        return output.requiresSpatialChoice ? .spatial(output.trackID) : .ordinary
    }

    public var appliedAmplitude: Float? { output?.appliedAmplitude }

    public func set(_ level: PlayerVolumeBoost, spatial: Bool) -> Bool {
        output?.set(level.amplitude, replacingSpatialAudio: spatial) ?? false
    }

    public func bind(player: AVPlayer, item: AVPlayerItem, isHLS: Bool, reader: @escaping NativePlaybackGainReader,
                     changed: @escaping @MainActor () -> Void) {
        guard self.player !== player || self.item !== item else { return }
        stop()
        self.item = item
        self.player = player
        let update: @Sendable (Bool) -> Void = { [weak self, weak player, weak item] selectionChanged in
            Task { @MainActor in
                guard let self, let player, let item, self.item === item, self.player === player,
                      player.currentItem === item else { return }
                guard item.status == .readyToPlay, !player.isExternalPlaybackActive else {
                    self.read?.cancel()
                    self.clearOutputs()
                    changed()
                    return
                }
                let active = item.tracks.filter(\.isEnabled).compactMap(\.assetTrack)
                    .filter { $0.mediaType == .audio }.map { Int($0.trackID) }
                if isHLS {
                    if !selectionChanged, let output = self.output, active == [output.trackID] { return }
                    // Suspend the old rendition immediately; a following tracks notification may
                    // cancel the read, but must not cancel the suspension across an HLS seek.
                    self.suspendOutput()
                    changed()
                }
                self.read?.cancel()
                self.read = Task { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    do {
                        let track = isHLS ? nil : try await self.selectedProgressiveTrack(on: item)
                        try Task.checkCancellation()
                        if self.progressiveChoices != nil, track == nil {
                            self.clearOutputs()
                            changed()
                            return
                        }
                        if !isHLS {
                            let selected = track.map { [Int($0.trackID)] } ?? active
                            // Installing a progressive mix notifies selection without changing it.
                            if let output = self.output, selected == [output.trackID] { return }
                            self.suspendOutput()
                            changed()
                        }
                        guard self.item === item, player.currentItem === item else { return }
                        let output = try await reader(player, item, isHLS, track)
                        guard !Task.isCancelled, self.item === item, player.currentItem === item else { return }
                        if let suspended = self.suspended, let output, suspended.adoptSelection(from: output) {
                            self.output = suspended
                        } else {
                            self.suspended?.stop()
                            self.output = output
                        }
                        self.suspended = nil
                        self.output?.onChange = changed
                        changed()
                    } catch {
                        if !Task.isCancelled {
                            self.clearOutputs()
                            changed()
                            PlozzLog.playback.debug("Could not read the native audio format for Volume Boost")
                        }
                    }
                }
            }
        }
        observers = [item.observe(\.status, options: [.initial]) { _, _ in update(false) },
                     item.observe(\.tracks) { _, _ in update(false) },
                     player.observe(\.isExternalPlaybackActive) { _, _ in update(false) }]
        selection = NotificationCenter.default.addObserver(forName: AVPlayerItem.mediaSelectionDidChangeNotification,
            object: item, queue: nil) { _ in update(true) }
    }

    private func selectedProgressiveTrack(on item: AVPlayerItem) async throws -> AVAssetTrack? {
        if !checkedProgressiveChoices {
            if let group = try await item.asset.loadMediaSelectionGroup(for: .audible), group.options.count > 1 {
                let choices = await NativeAudioSelection.read(group: group, asset: item.asset, provider: [])
                try Task.checkCancellation()
                progressiveChoices = choices
            }
            try Task.checkCancellation()
            checkedProgressiveChoices = true
        }
        guard let choices = progressiveChoices else { return nil }
        let selected = await NativeMediaSelectionReader.shared.read(item: item, group: choices.group)?.option
        return choices.choices.first { $0.option == selected }?.assetTrack
    }

    private func clearOutputs() {
        suspended?.stop()
        suspended = nil
        output?.onChange = nil
        output?.stop()
        output = nil
    }

    private func suspendOutput() {
        guard let output else { return }
        if output.suspendForSelection() { suspended = output }
        else { output.stop() }
        self.output = nil
    }

    public func stop() {
        clearOutputs()
        read?.cancel()
        read = nil
        observers.removeAll()
        if let selection { NotificationCenter.default.removeObserver(selection) }
        selection = nil
        progressiveChoices = nil
        checkedProgressiveChoices = false
        item = nil
        player = nil
    }

    deinit {
        read?.cancel()
        if let selection { NotificationCenter.default.removeObserver(selection) }
        let cleanup: @MainActor @Sendable () -> Void = { [suspended, output] in
            suspended?.stop()
            output?.onChange = nil
            output?.stop()
        }
        if Thread.isMainThread { MainActor.assumeIsolated { cleanup() } }
        else { Task { @MainActor in cleanup() } }
    }
}
