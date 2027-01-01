import CoreModels
import Foundation

struct LiveBufferAdaptationSignals {
    struct Output: Equatable {
        var stalled = false
        var stableSeconds: TimeInterval = 0
    }

    static let stableBatchSeconds: TimeInterval = 60
    static let maximumTickSeconds: TimeInterval = 2

    private var stallStartedAt: TimeInterval?
    private var stallReported = false
    private var lastStableTickAt: TimeInterval?
    private var pendingStableSeconds: TimeInterval = 0

    mutating func observe(isStalling: Bool, isStablePlaying: Bool, at uptime: TimeInterval) -> Output {
        var output = Output()
        if isStalling {
            lastStableTickAt = nil
            let started = stallStartedAt ?? uptime
            stallStartedAt = started
            if !stallReported, uptime - started >= LiveBufferAdaptation.minimumStallSeconds {
                stallReported = true
                pendingStableSeconds = 0
                output.stalled = true
            }
            return output
        }
        stallStartedAt = nil
        stallReported = false
        guard isStablePlaying else {
            lastStableTickAt = nil
            return output
        }
        if let last = lastStableTickAt {
            pendingStableSeconds += min(max(0, uptime - last), Self.maximumTickSeconds)
        }
        lastStableTickAt = uptime
        if pendingStableSeconds >= Self.stableBatchSeconds {
            output.stableSeconds = pendingStableSeconds
            pendingStableSeconds = 0
        }
        return output
    }

    mutating func flush() -> TimeInterval {
        defer { self = LiveBufferAdaptationSignals() }
        return pendingStableSeconds
    }
}
