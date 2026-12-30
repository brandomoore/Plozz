#if canImport(AVFoundation)
import Foundation
import Observation
import CoreModels

@MainActor
@Observable
final class HDRTransitionModel {
    private(set) var veilOpacity: Double = 0

    struct Configuration: Sendable {
        var maxBlackout: TimeInterval = 4.5
        var frameRateMaxBlackout: TimeInterval = 2.0
        var minVeil: TimeInterval = 0.35
        var veilFade: TimeInterval = 0.35
        var fastFade: TimeInterval = 0.15
        var exitSettleTimeout: TimeInterval = 5.0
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

    enum ExitDestination { case dismissal, episodeHandoff }
    private(set) var exitDestination: ExitDestination?
    var isExiting: Bool { exitDestination != nil }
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

    static func dynamicRangeWillSwitch(from current: HDRDisplayMode, to next: HDRDisplayMode) -> Bool {
        current != next
    }

    var isVeiled: Bool { veilOpacity > 0 }

    @discardableResult
    func beginTransition(from current: HDRDisplayMode, to next: HDRDisplayMode) -> Bool {
        guard Self.dynamicRangeWillSwitch(from: current, to: next) else { return false }
        raiseVeil(kind: isDynamicRangeFadeEnabled ? .dynamicRange : .frameRate)
        return true
    }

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
            raiseVeil(kind: isDynamicRangeFadeEnabled ? .dynamicRange : .frameRate)
            return
        }
        _ = beginTransition(
            from: HDRDisplayMode(previousRange),
            to: HDRDisplayMode(nextRange)
        )
    }

    func beginProbeTransition(replacing displayMode: HDRDisplayMode? = nil, hint: SourceDynamicRange? = nil) {
        guard !isAwaitingProbeResolution else { return }
        restartProbeTransition(replacing: displayMode, hint: hint)
    }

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
                if isVeiled { entryKind = .frameRate } else { armVeil(kind: .frameRate) }
                if didSettle { scheduleRevealAfterSettle() }
            } else {
                lowerVeil()
            }
        } else {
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

    func cancelTransition() {
        if isExiting { finishExit() }
        exitDestination = nil
        lowerVeil()
    }

    // MARK: - Exit (HDR/DV → SDR on leaving playback)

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
            self?.finishExit()
        }
        return true
    }

    func awaitVeilOpaque() async {
        try? await sleep(fadeDuration)
    }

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
