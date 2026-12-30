#if canImport(AVFoundation)
import Foundation
import Observation
import SwiftUI

public enum DisplayTransitionKind: Sendable, Equatable {
    case dynamicRange
    case frameRate
}

/// Some TVs physically switch modes after tvOS reports completion and the player disappears. The
/// veil must outlive the player and the reported switch.
@MainActor
@Observable
public final class DisplayVeilModel {
    public private(set) var veilOpacity: Double = 0

    public private(set) var isEngaged = false

    public struct Configuration: Sendable {
        /// Some TVs never report the end of an HDR-to-SDR switch, so the fallback must
        /// cover the physical switch without a callback.
        public var noSettleHold: TimeInterval = 2.5
        public var frameRateNoSettleHold: TimeInterval = 2.0
        public var frameRateMaxPostSettle: TimeInterval = 1.6
        public var fadeOut: TimeInterval = 0.4
        public var frameRateFadeOut: TimeInterval = 0.7
        public var minPostSettle: TimeInterval = 0.8
        public var maxPostSettle: TimeInterval = 2.2
        public var settleLagMultiplier: Double = 1.0
        public var safetyCap: TimeInterval = 6.0
        public init(
            noSettleHold: TimeInterval = 2.5,
            frameRateNoSettleHold: TimeInterval = 2.0,
            frameRateMaxPostSettle: TimeInterval = 1.6,
            fadeOut: TimeInterval = 0.4,
            frameRateFadeOut: TimeInterval = 0.7,
            minPostSettle: TimeInterval = 0.8,
            maxPostSettle: TimeInterval = 2.2,
            settleLagMultiplier: Double = 1.0,
            safetyCap: TimeInterval = 6.0
        ) {
            self.noSettleHold = noSettleHold
            self.frameRateNoSettleHold = frameRateNoSettleHold
            self.frameRateMaxPostSettle = frameRateMaxPostSettle
            self.fadeOut = fadeOut
            self.frameRateFadeOut = frameRateFadeOut
            self.minPostSettle = minPostSettle
            self.maxPostSettle = maxPostSettle
            self.settleLagMultiplier = settleLagMultiplier
            self.safetyCap = safetyCap
        }
    }

    public let configuration: Configuration
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let now: @Sendable () -> TimeInterval

    private var capTask: Task<Void, Never>?
    private var holdTask: Task<Void, Never>?
    private var engagedAt: TimeInterval = 0
    private var engagedKind: DisplayTransitionKind = .dynamicRange

    public init(
        configuration: Configuration = Configuration(),
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        }
    ) {
        self.configuration = configuration
        self.now = now
        self.sleep = sleep
    }

    public var isVeiled: Bool { veilOpacity > 0 }

    public var fadeOutDuration: TimeInterval {
        engagedKind == .frameRate ? configuration.frameRateFadeOut : configuration.fadeOut
    }

    /// Engage before dismissing the player so the window veil is already black when the
    /// player's cover disappears.
    public func engage(kind: DisplayTransitionKind = .dynamicRange) {
        cancelTasks()
        isEngaged = true
        veilOpacity = 1
        engagedAt = now()
        engagedKind = kind
        DisplayTransitionDiagnostics.emit("windowVeil engage kind=\(kind)")

        let sleep = self.sleep
        let fallback = kind == .frameRate
            ? configuration.frameRateNoSettleHold
            : configuration.noSettleHold
        holdTask = Task { @MainActor [weak self] in
            try? await sleep(fallback)
            guard !Task.isCancelled else { return }
            self?.lower()
        }
        let cap = configuration.safetyCap
        capTask = Task { @MainActor [weak self] in
            try? await sleep(cap)
            guard !Task.isCancelled else { return }
            self?.lower()
        }
    }

    public func displayDidSettle() {
        guard isEngaged else { return }
        let gap = max(0, now() - engagedAt)
        let buffer = postSettleHold(forGap: gap, kind: engagedKind)
        DisplayTransitionDiagnostics.emit(String(format: "windowVeil settle gap=%.0fms hold=%.0fms", gap * 1000, buffer * 1000))

        holdTask?.cancel()
        let sleep = self.sleep
        holdTask = Task { @MainActor [weak self] in
            try? await sleep(buffer)
            guard !Task.isCancelled else { return }
            self?.lower()
        }
    }

    public func postSettleHold(
        forGap gap: TimeInterval,
        kind: DisplayTransitionKind = .dynamicRange
    ) -> TimeInterval {
        let scaled = gap * configuration.settleLagMultiplier
        let ceiling = kind == .frameRate
            ? configuration.frameRateMaxPostSettle
            : configuration.maxPostSettle
        return min(ceiling, max(configuration.minPostSettle, scaled))
    }

    public func lower() {
        cancelTasks()
        if isEngaged {
            DisplayTransitionDiagnostics.emit(String(format: "windowVeil lower after=%.0fms fade=%.0fms",
                                                     max(0, now() - engagedAt) * 1000, fadeOutDuration * 1000))
        }
        isEngaged = false
        guard veilOpacity != 0 else { return }
        withAnimation(.easeInOut(duration: fadeOutDuration)) {
            veilOpacity = 0
        }
    }

    private func cancelTasks() {
        capTask?.cancel()
        capTask = nil
        holdTask?.cancel()
        holdTask = nil
    }
}
#endif
