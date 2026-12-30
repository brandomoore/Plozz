#if canImport(SwiftUI)
import CoreModels
import Foundation
import Observation

@MainActor
@Observable
public final class GlassPerformanceModel {
    public private(set) var budget: GlassPerformanceBudget

    private var demandingSources = 0
    private var hdrSources = 0

    public init(physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory) {
        budget = .forHardware(physicalMemoryBytes: physicalMemoryBytes)
    }

    public func beginDemandingPlayback(isHDR: Bool = false) {
        demandingSources += 1
        if isHDR { hdrSources += 1 }
        refresh()
    }

    public func endDemandingPlayback(isHDR: Bool = false) {
        guard demandingSources > 0 else { return }
        demandingSources -= 1
        if isHDR, hdrSources > 0 { hdrSources -= 1 }
        refresh()
    }

    public func resetPlaybackDemand() {
        guard demandingSources != 0 || hdrSources != 0 else { return }
        demandingSources = 0
        hdrSources = 0
        refresh()
    }

    private func refresh() {
        budget.contentIsDemanding = demandingSources > 0
        budget.contentIsHDR = hdrSources > 0
    }
}
#endif
