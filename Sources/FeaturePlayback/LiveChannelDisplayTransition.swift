#if canImport(AVFoundation)
import CoreModels
import Foundation
import Observation

@MainActor
@Observable
final class LiveChannelDisplayTransition {
    let veil: HDRTransitionModel
    private(set) var isExiting = false
    private var generation = UUID()
    private var acceptsDisplayEvents = false
    private var pendingRange: EffectiveDynamicRange?
    private let displayCanSwitchMode: @MainActor () -> Bool

    var hidesControls: Bool { !isExiting && veil.isVeiled }

    init(
        veil: HDRTransitionModel? = nil,
        displayCanSwitchMode: @escaping @MainActor () -> Bool = { true }
    ) {
        self.veil = veil ?? HDRTransitionModel()
        self.displayCanSwitchMode = displayCanSwitchMode
    }

    func beginPlayback(
        isFullscreen: Bool, changesSource: Bool, range: SourceDynamicRange?,
        settings: PlaybackSettings
    ) -> UUID {
        reset()
        veil.isDynamicRangeFadeEnabled = settings.fadeOnDynamicRangeChange
        veil.isFrameRateFadeEnabled = settings.fadeOnFrameRateChange
        if isFullscreen, displayCanSwitchMode() {
            let hint = changesSource ? nil : range
            pendingRange = .awaitingEngineProbe(hint: hint)
            veil.beginProbeTransition(
                replacing: changesSource ? range.map(HDRDisplayMode.init) : .sdr, hint: hint)
        }
        return generation
    }

    func preparePlaybackImmediatelyIfUnveiled(_ token: UUID) -> Bool {
        guard !veil.isVeiled, token == generation else { return false }
        acceptsDisplayEvents = true
        return true
    }

    func preparePlayback(_ token: UUID) async -> Bool {
        if veil.isVeiled { await veil.awaitVeilOpaque() }
        guard token == generation, !Task.isCancelled else { return false }
        acceptsDisplayEvents = true
        return true
    }

    func beginModeSwitch(
        from current: HDRDisplayMode, to next: HDRDisplayMode, settings: PlaybackSettings
    ) -> UUID? {
        reset()
        veil.isDynamicRangeFadeEnabled = settings.fadeOnDynamicRangeChange
        veil.isFrameRateFadeEnabled = settings.fadeOnFrameRateChange
        guard displayCanSwitchMode() else { return nil }
        veil.raiseVeil(kind: current == next ? .frameRate : .dynamicRange)
        return veil.isVeiled ? generation : nil
    }

    func update(range: SourceDynamicRange?, hasPresentedFrame: Bool, failed: Bool) {
        guard !isExiting, acceptsDisplayEvents else { return }
        if failed {
            reset()
        } else if hasPresentedFrame, let range, let pendingRange {
            self.pendingRange = nil
            veil.reconcile(from: pendingRange, to: .resolved(range, authority: .engineProbe))
        }
    }

    func displayDidSettle() {
        guard acceptsDisplayEvents else { return }
        veil.displayDidSettle()
    }

    static func exitKind(
        range: SourceDynamicRange?, settings: PlaybackSettings
    ) -> DisplayTransitionKind? {
        if (range == nil || range?.isHDR == true), settings.fadeOnDynamicRangeChange {
            return .dynamicRange
        }
        return settings.fadeOnFrameRateChange ? .frameRate : nil
    }

    func beginExit(kind: DisplayTransitionKind?) -> UUID? {
        guard !isExiting else { return nil }
        reset()
        isExiting = true
        veil.beginExit(kind: kind)
        return generation
    }

    func finishExit(
        _ token: UUID, kind: DisplayTransitionKind?, windowVeil: DisplayVeilModel?,
        restoreOutput: @MainActor () -> Void, dismiss: @MainActor () -> Void
    ) async {
        if kind != nil { await veil.awaitVeilOpaque() }
        guard token == generation, !Task.isCancelled else { return }
        acceptsDisplayEvents = true
        if let kind { windowVeil?.engage(kind: kind) }
        restoreOutput()
        if kind != nil, windowVeil == nil { await veil.waitForExit() }
        guard token == generation, !Task.isCancelled else { return }
        dismiss()
    }

    func reset() {
        generation = UUID()
        acceptsDisplayEvents = false
        pendingRange = nil
        isExiting = false
        veil.cancelTransition()
    }
}
#endif
