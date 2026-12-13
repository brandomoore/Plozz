#if canImport(AVFoundation)
import CoreModels
import Foundation
import Observation

/// Retained Live TV players use the same local and root veils as ordinary playback.
@MainActor
@Observable
final class LiveChannelDisplayTransition {
    let veil: HDRTransitionModel
    private(set) var isExiting = false
    private(set) var waitsForSourceRange = false
    private var generation = UUID()
    private var acceptsDisplayEvents = false
    private var pendingRange: EffectiveDynamicRange?
    // nil outside a retained SDR promotion; otherwise records what tvOS actually did.
    private var promotedSDRDidSwitch: Bool?

    var hidesControls: Bool { !isExiting && veil.isVeiled }

    init(veil: HDRTransitionModel? = nil) {
        self.veil = veil ?? HDRTransitionModel()
    }

    func beginPlayback(
        isFullscreen: Bool, changesSource: Bool, range: SourceDynamicRange?,
        wasMatchingDisplay: Bool = false, retainsPresentedPreview: Bool = false, settings: PlaybackSettings
    ) -> UUID {
        reset()
        veil.isDynamicRangeFadeEnabled = settings.fadeOnDynamicRangeChange
        veil.isFrameRateFadeEnabled = settings.fadeOnFrameRateChange
        if isFullscreen {
            if !changesSource, retainsPresentedPreview, range == .sdr {
                promotedSDRDidSwitch = false
                return generation
            }
            // A replaced player's range describes the old source, not the incoming channel.
            let hint = changesSource ? nil : range
            let previous = changesSource && wasMatchingDisplay ? range.map(HDRDisplayMode.init) : .sdr
            if hint == nil, previous?.isHDR != true,
               settings.fadeOnDynamicRangeChange, !settings.fadeOnFrameRateChange {
                // Probe in the guide's output mode. Only a confirmed range switch needs black.
                waitsForSourceRange = true
                return generation
            }
            pendingRange = .awaitingEngineProbe(hint: hint)
            veil.beginProbeTransition(replacing: previous, hint: hint)
        }
        return generation
    }

    /// Fast path when no fade veil is active: accept display events synchronously without an async Task hop.
    func preparePlaybackImmediatelyIfUnveiled(_ token: UUID) -> Bool {
        guard !veil.isVeiled, token == generation else { return false }
        acceptsDisplayEvents = true
        return true
    }

    /// The output policy/load must not run until the existing fade reaches black.
    func preparePlayback(_ token: UUID) async -> Bool {
        if veil.isVeiled { await veil.awaitVeilOpaque() }
        guard token == generation, !Task.isCancelled else { return false }
        acceptsDisplayEvents = true
        return true
    }

    func update(range: SourceDynamicRange?, hasPresentedFrame: Bool, audioOnly: Bool = false, failed: Bool) {
        guard !isExiting, acceptsDisplayEvents, !waitsForSourceRange else { return }
        if failed || audioOnly {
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

    func displayWillSwitch() {
        guard acceptsDisplayEvents, !isExiting, promotedSDRDidSwitch != nil else { return }
        promotedSDRDidSwitch = true
        veil.beginFrameRateTransition()
    }

    func exitKindForCurrentPlayback(range: SourceDynamicRange?, settings: PlaybackSettings) -> DisplayTransitionKind? {
        if range == .sdr, promotedSDRDidSwitch == false { return nil }
        return Self.exitKind(range: range, settings: settings)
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
        // Engage after the local fade, before restoring output or exposing the guide.
        if let kind { windowVeil?.engage(kind: kind) }
        restoreOutput()
        if kind != nil, windowVeil == nil { await veil.waitForExit() }
        guard token == generation, !Task.isCancelled else { return }
        dismiss()
    }

    func reset() {
        generation = UUID()
        acceptsDisplayEvents = false
        waitsForSourceRange = false
        pendingRange = nil
        promotedSDRDidSwitch = nil
        isExiting = false
        veil.cancelTransition()
    }
}
#endif
