import AVFoundation
import CoreModels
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
public protocol NativePlaybackGainOutput: AnyObject {
    var trackID: Int { get }
    var requiresSpatialChoice: Bool { get }
    var refused: Bool { get }
    var appliedAmplitude: Float? { get }
    var onChange: (@MainActor () -> Void)? { get set }
    func set(_ level: Float, replacingSpatialAudio: Bool) -> Bool
    func stop()
}

public typealias NativePlaybackGainReader = @MainActor (AVPlayer, AVPlayerItem, Bool) async throws -> (any NativePlaybackGainOutput)?
