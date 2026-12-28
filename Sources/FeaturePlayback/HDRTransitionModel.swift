#if canImport(AVFoundation)
import Foundation
import Observation
import CoreModels

/// Smooths the ugly flash/black-snap the TV produces while it re-syncs its HDMI
/// display mode when **entering** or **leaving** HDR / Dolby Vision playback.
///
/// When the dynamic range actually changes, we fade the UI to black (raise a
/// veil) so the panel's mode switch happens behind black, then fade back in once
/// the display reports it has settled (`AVDisplayManager` mode-switch-end) — or,
/// as a hard guarantee, once a safety timeout elapses. The timeout means a
/// missing/late settle callback can **never** strand the user on a black screen.
///
/// This is provider-agnostic: it keys off the effective source range, which may
/// begin as a provider hint and later be corrected by the playback engine. The
/// platform wiring (observing the display manager) lives in the view; this model
/// owns only the testable timing/decision logic.
@MainActor
@Observable
final class HDRTransitionModel {
    /// Veil opacity: `0` = fully clear, `1` = fully black. The view animates a
    /// black overlay to this value.
    private(set) var veilOpacity: Double = 0

    struct Configuration: Sendable {
        /// Absolute cap on how long the veil may stay up waiting for the display
        /// to settle on the **enter** path. The safety net that prevents a
        /// permanent black screen.
        var maxBlackout: TimeInterval = 4.5
        var frameRateMaxBlackout: TimeInterval = 2.0
        /// Minimum time the veil stays up after a settle signal, so a
        /// near-instant settle doesn't cause a visible flicker.
        var minVeil: TimeInterval = 0.35
        /// How long to wait for the black veil to finish fading in before we let
        /// the caller tear the HDR surface down. Matches the view's veil-fade
        /// animation so the panel's mode switch never shows through a half-faded
        /// frame (the "pre-empt": go solid black *before* the switch starts).
        var veilFade: TimeInterval = 0.35
        /// On-demand transition when there is no matching handshake to wait for.
        var fastFade: TimeInterval = 0.15
        /// Absolute cap on how long the veil may stay up on the **exit** path
        /// while we wait for the display to finish switching HDR/DV → SDR. The TV
        /// can legitimately take 1–3s for that physical HDMI switch, so this is
        /// deliberately generous; it only fires as a last resort if the
        /// mode-switch-end callback never arrives, so the user is never stranded.
        var exitSettleTimeout: TimeInterval = 5.0
        /// The same cap for a **frame-rate-only** exit (Match Frame Rate dropping
        /// the display back to the UI's rate). A refresh-rate change is a much
        /// cheaper handshake than a dynamic-range one, and it may not report a
        /// mode-switch-end at all, so this is deliberately tighter — leaving an
        /// SDR title must still feel instant.
        var frameRateExitSettleTimeout: TimeInterval = 2.0
        init(
            maxBlackout: TimeInterval = 4.5,
            frameRateMaxBlackout: TimeInterval = 2.0,
            minVeil: TimeInterval = 0.35,
            veilFade: TimeInterval = 0.35,
            fastFade: TimeInterval = 0.15,
            exitSettleTimeout: TimeInterval = 5.0,
            frameRateExitSettleTimeout: TimeInterval = 2.0
        ) {
            self.maxBlackout = maxBlackout
            self.frameRateMaxBlackout = frameRateMaxBlackout
            self.minVeil = minVeil
            self.veilFade = veilFade
            self.fastFade = fastFade
            self.exitSettleTimeout = exitSettleTimeout
            self.frameRateExitSettleTimeout = frameRateExitSettleTimeout
        }
    }

    let configuration: Configuration
    private var usesFastFade = false
    var fadeDuration: TimeInterval { usesFastFade ? configuration.fastFade : configuration.veilFade }
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    /// Mirrors the profile's dynamic-range preference without suppressing a
    /// separately enabled frame-rate fade. Exit preferences are gated by the caller.
    var isDynamicRangeFadeEnabled = true {
        didSet {
            guard !isDynamicRangeFadeEnabled, oldValue, !isExiting, entryKind == .dynamicRange else { return }
            lowerVeil()
        }
    }

    var isFrameRateFadeEnabled = false {
        didSet {
            guard !isFrameRateFadeEnabled, oldValue, !isExiting, entryKind == .frameRate else { return }
            lowerVeil()
        }
    }

    private var safetyTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private var isAwaitingProbeResolution = false
    private var didSettleWhileAwaitingProbe = false
    private var preProbeDisplayMode: HDRDisplayMode?
    private var preProbeHint: SourceDynamicRange?
    private var entryKind: DisplayTransitionKind?

    /// True between `beginExit` and the moment the exit wait resolves (settle or
    /// timeout). While exiting, the veil is held fully black continuously and is
    /// only removed when the caller dismisses the player (which tears the veil
    /// down with the view) — so black covers the player-dismiss → Home handoff.
    enum ExitDestination { case dismissal, episodeHandoff }
    private(set) var exitDestination: ExitDestination?
    var isExiting: Bool { exitDestination != nil }
    /// Set once the exit wait has resolved, so a late `waitForExit()` returns
    /// immediately and `finishExit()` can never resume a continuation twice.
    private var exitFinished = false
    private var exitWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        configuration: Configuration = Configuration(),
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        }
    ) {
        self.configuration = configuration
        self.sleep = sleep
    }

    /// Whether moving the display from `current` range to `next` requires hiding
    /// a mode switch. Pure: true only when the dynamic-range class changes.
    static func dynamicRangeWillSwitch(from current: HDRDisplayMode, to next: HDRDisplayMode) -> Bool {
        current != next
    }

    /// True while the veil is covering (any non-trivial opacity).
    var isVeiled: Bool { veilOpacity > 0 }

    /// Begin a transition if the dynamic range will switch between `current` and
    /// `next`. Returns whether a veil was raised. Used for both enter
    /// (`.sdr → HDR/DV`) and the SDR-restore on leave (`HDR/DV → .sdr`).
    @discardableResult
    func beginTransition(from current: HDRDisplayMode, to next: HDRDisplayMode) -> Bool {
        guard Self.dynamicRangeWillSwitch(from: current, to: next) else { return false }
        raiseVeil(kind: isDynamicRangeFadeEnabled ? .dynamicRange : .frameRate)
        return true
    }

    /// Synchronize a newly mounted view with a probe already in flight.
    func synchronize(
        with range: EffectiveDynamicRange,
        inheritedPreservedRange: SourceDynamicRange? = nil
    ) {
        guard range.isAwaitingEngineProbe else { return }
        restartProbeTransition(
            replacing: inheritedPreservedRange.map(HDRDisplayMode.init) ?? .sdr,
            hint: range.bestAvailable
        )
    }

    /// Reconcile provider hints and later engine truth without raising a second
    /// veil when the probe merely confirms the pending transition.
    func reconcile(
        from previous: EffectiveDynamicRange,
        to next: EffectiveDynamicRange,
        inheritedPreservedRange: SourceDynamicRange? = nil
    ) {
        if next.isAwaitingEngineProbe {
            restartProbeTransition(
                replacing: previous.bestAvailable.map(HDRDisplayMode.init),
                hint: next.bestAvailable
            )
            return
        }

        guard let nextRange = next.bestAvailable else { return }
        if previous.isAwaitingEngineProbe {
            let preservedModeWasConfirmed = inheritedPreservedRange
                .map(HDRDisplayMode.init) == HDRDisplayMode(nextRange)
            resolveProbeTransition(
                with: nextRange,
                inheritedPreservedRange: inheritedPreservedRange,
                preservedModeWasConfirmed: preservedModeWasConfirmed
            )
            return
        }

        guard let previousRange = previous.bestAvailable else {
            if nextRange.isHDR {
                _ = beginTransition(from: .sdr, to: HDRDisplayMode(nextRange))
            }
            return
        }
        if previousRange.isHDR,
           nextRange.isHDR,
           previous.authority == .engineProbe,
           next.authority != .engineProbe {
            // Plozzigen owns and clears its criteria before NativeVideoEngine
            // applies its own. Equal content classes still cross SDR in between.
            raiseVeil(kind: isDynamicRangeFadeEnabled ? .dynamicRange : .frameRate)
            return
        }
        _ = beginTransition(
            from: HDRDisplayMode(previousRange),
            to: HDRDisplayMode(nextRange)
        )
    }

    /// Known SDR uses only the frame-rate preference unless replacing HDR output.
    func beginProbeTransition(replacing displayMode: HDRDisplayMode? = nil, hint: SourceDynamicRange? = nil) {
        guard !isAwaitingProbeResolution else { return }
        restartProbeTransition(replacing: displayMode, hint: hint)
    }

    /// Starts a fresh probe window even when the prior load was also pending.
    func restartProbeTransition(replacing displayMode: HDRDisplayMode? = nil, hint: SourceDynamicRange? = nil,
                                keepingRange: Bool = false) {
        cancelTasks()
        exitDestination = nil
        isAwaitingProbeResolution = true
        didSettleWhileAwaitingProbe = false
        if let displayMode {
            preProbeDisplayMode = displayMode
        }
        preProbeHint = hint
        let needsDynamicRangeFade = !keepingRange && (hint != .sdr || preProbeDisplayMode?.isHDR == true)
        let kind: DisplayTransitionKind? = needsDynamicRangeFade && isDynamicRangeFadeEnabled
            ? .dynamicRange : (isFrameRateFadeEnabled ? .frameRate : nil)
        armVeil(kind: kind)
    }

    private func resolveProbeTransition(
        with range: SourceDynamicRange,
        inheritedPreservedRange: SourceDynamicRange?,
        preservedModeWasConfirmed: Bool
    ) {
        guard isAwaitingProbeResolution else { return }

        let didSettle = didSettleWhileAwaitingProbe
        isAwaitingProbeResolution = false
        if preservedModeWasConfirmed {
            lowerVeil()
        } else if !range.isHDR && inheritedPreservedRange == nil && preProbeDisplayMode?.isHDR != true {
            if isFrameRateFadeEnabled {
                // Keep the original deadline when an unknown source proves SDR.
                if isVeiled { entryKind = .frameRate } else { armVeil(kind: .frameRate) }
                if didSettle { scheduleRevealAfterSettle() }
            } else {
                lowerVeil()
            }
        } else {
            // The probe can also contradict a range retained from the outgoing episode.
            if preProbeHint.map(HDRDisplayMode.init) != HDRDisplayMode(range),
               isDynamicRangeFadeEnabled, entryKind != .dynamicRange {
                armVeil(kind: .dynamicRange)
            }
            if didSettle { scheduleRevealAfterSettle() }
        }
        didSettleWhileAwaitingProbe = false
    }

    func beginFrameRateTransition() {
        guard isFrameRateFadeEnabled, !isVeiled, !isExiting else { return }
        raiseVeil(kind: .frameRate)
    }

    /// Raise the veil with a bounded wait for the corresponding display change.
    func raiseVeil(kind: DisplayTransitionKind = .dynamicRange) {
        cancelTasks()
        exitDestination = nil
        isAwaitingProbeResolution = false
        didSettleWhileAwaitingProbe = false
        let enabled = kind == .dynamicRange ? isDynamicRangeFadeEnabled : isFrameRateFadeEnabled
        armVeil(kind: enabled ? kind : nil)
    }

    private func armVeil(kind: DisplayTransitionKind?) {
        cancelTasks()
        usesFastFade = false
        let wasRaised = kind != nil && entryKind == kind && veilOpacity == 1
        entryKind = kind
        veilOpacity = kind == nil ? 0 : 1
        guard let kind else { return }
        if !wasRaised { DisplayTransitionDiagnostics.emit("playerVeil raise kind=\(kind) exiting=\(isExiting)") }
        let sleep = self.sleep
        let timeout = kind == .frameRate ? configuration.frameRateMaxBlackout : configuration.maxBlackout
        safetyTask = Task { @MainActor [weak self] in
            try? await sleep(timeout)
            guard !Task.isCancelled else { return }
            self?.lowerVeil()
        }
    }

    /// The display finished switching modes (`AVDisplayManager` mode-switch-end).
    /// On the **exit** path this resolves the exit wait (after a short hold) while
    /// keeping the veil black; on the **enter** path it holds for `minVeil` then
    /// reveals. No-op if the veil isn't up or a reveal/finish is already scheduled.
    func displayDidSettle() {
        DisplayTransitionDiagnostics.emit("playerVeil settle veiled=\(veilOpacity > 0) exiting=\(isExiting)")
        guard !usesFastFade else { return }
        if isExiting {
            finishExitAfterHold()
            return
        }
        if isAwaitingProbeResolution {
            didSettleWhileAwaitingProbe = true
            return
        }
        scheduleRevealAfterSettle()
    }

    private func scheduleRevealAfterSettle() {
        guard veilOpacity > 0, settleTask == nil else { return }
        let sleep = self.sleep
        let hold = configuration.minVeil
        settleTask = Task { @MainActor [weak self] in
            try? await sleep(hold)
            guard !Task.isCancelled else { return }
            self?.lowerVeil()
        }
    }

    /// Drop the veil now and cancel any pending reveal/timeout work.
    func lowerVeil() {
        if veilOpacity > 0 { DisplayTransitionDiagnostics.emit("playerVeil lower") }
        cancelTasks()
        isAwaitingProbeResolution = false
        didSettleWhileAwaitingProbe = false
        preProbeDisplayMode = nil
        preProbeHint = nil
        entryKind = nil
        veilOpacity = 0
    }

    /// Retained players can supersede an exit without destroying their view.
    func cancelTransition() {
        if isExiting { finishExit() }
        exitDestination = nil
        lowerVeil()
    }

    // MARK: - Exit (HDR/DV → SDR on leaving playback)

    /// Begin the exit transition when leaving playback. `kind` says which display
    /// handshake the black is hiding: `.dynamicRange` for HDR/Dolby-Vision → SDR,
    /// `.frameRate` for the Match Frame Rate drop back to the UI's refresh rate.
    /// Raises the veil to full black and arms the exit safety timeout, then returns
    /// `true`; the caller must `awaitVeilOpaque()`, trigger the restore, `await
    /// waitForExit()`, and only then dismiss. Returns `false` for `nil` (nothing to
    /// hide — the caller dismisses immediately, raising no needless black).
    @discardableResult
    func beginExit(kind: DisplayTransitionKind?) -> Bool {
        guard let kind else { return false }
        usesFastFade = false
        cancelTasks()
        isAwaitingProbeResolution = false
        didSettleWhileAwaitingProbe = false
        exitDestination = .dismissal
        exitFinished = false
        veilOpacity = 1
        let sleep = self.sleep
        let timeout = kind == .frameRate
            ? configuration.frameRateExitSettleTimeout
            : configuration.exitSettleTimeout
        safetyTask = Task { @MainActor [weak self] in
            try? await sleep(timeout)
            guard !Task.isCancelled else { return }
            // Never strand the user on black: if mode-switch-end never arrives,
            // resolve the exit wait so the caller dismisses anyway.
            self?.finishExit()
        }
        return true
    }

    /// Wait for the black veil to finish fading in before the caller tears the
    /// HDR surface down, so the panel's mode switch starts behind solid black
    /// (the pre-empt) and never shows through a half-faded frame.
    func awaitVeilOpaque() async {
        try? await sleep(fadeDuration)
    }

    /// A nil handshake still fades, but never arms a display-settle timer.
    func beginOnDemandExit(kind: DisplayTransitionKind?, destination: ExitDestination = .dismissal) {
        if !beginExit(kind: kind) {
            cancelTransition()
            usesFastFade = true
            exitFinished = true
            veilOpacity = 1
        }
        exitDestination = destination
    }

    func prepareOnDemandEntry(from previous: HDRDisplayMode, to range: EffectiveDynamicRange,
                              keptRange: SourceDynamicRange?, unchanged: Bool) async {
        guard !isExiting else { return }
        if range.isAwaitingEngineProbe {
            restartProbeTransition(replacing: keptRange.map(HDRDisplayMode.init) ?? previous,
                                   hint: keptRange ?? range.bestAvailable, keepingRange: keptRange != nil)
        } else if let incoming = range.bestAvailable, incoming.isHDR || previous.isHDR,
                  isDynamicRangeFadeEnabled {
            raiseVeil(kind: .dynamicRange)
        } else {
            raiseVeil(kind: .frameRate)
        }
        // The outgoing player left the display in this range AND frame rate.
        // Keep observing the probe in case it contradicts the prepared metadata.
        guard !unchanged else { return }
        if !isVeiled {
            usesFastFade = true
            veilOpacity = 1
        }
        await awaitVeilOpaque()
    }

    func didPrepareOnDemandEntry() {
        if usesFastFade && !isExiting { veilOpacity = 0 }
    }

    /// Suspend until the exit transition resolves — either the display reports it
    /// finished switching to SDR (mode-switch-end, after a short `minVeil` hold)
    /// or the exit safety timeout fires. Returns immediately if already resolved.
    /// The veil stays fully black for the entire wait, so the caller can dismiss
    /// straight into an already-SDR Home with no gap.
    func waitForExit() async {
        if exitFinished { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if exitFinished {
                continuation.resume()
            } else {
                exitWaiters.append(continuation)
            }
        }
    }

    /// Settle arrived during an exit: hold the veil for `minVeil` so the freshly
    /// restored SDR frame is stable, then resolve the exit wait. Armed at most once.
    private func finishExitAfterHold() {
        guard isExiting, !exitFinished, settleTask == nil else { return }
        let sleep = self.sleep
        let hold = configuration.minVeil
        settleTask = Task { @MainActor [weak self] in
            try? await sleep(hold)
            guard !Task.isCancelled else { return }
            self?.finishExit()
        }
    }

    /// Resolve the exit wait exactly once and wake every `waitForExit()` caller.
    /// Deliberately keeps `veilOpacity` at 1 — the veil is removed only when the
    /// caller dismisses the player, so black covers the dismiss → Home handoff.
    private func finishExit() {
        guard !exitFinished else { return }
        exitFinished = true
        cancelTasks()
        let waiters = exitWaiters
        exitWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func cancelTasks() {
        safetyTask?.cancel()
        safetyTask = nil
        settleTask?.cancel()
        settleTask = nil
    }
}
#endif
