import Foundation

struct ShareMetadataBudget: Equatable, Sendable {
    var itemsPerSlice: Int
    var sliceDuration: Duration
    var delayBetweenSlices: Duration

    static let minimumItemsPerSlice = 4
    static let maximumItemsPerSlice = 48

    var externalConcurrency: Int
    var externalItemsPerSlice: Int
    var externalSliceDuration: Duration

    init(
        itemsPerSlice: Int,
        sliceDuration: Duration,
        delayBetweenSlices: Duration,
        externalConcurrency: Int = 6,
        externalItemsPerSlice: Int = 48,
        externalSliceDuration: Duration = .seconds(15)
    ) {
        self.itemsPerSlice = itemsPerSlice
        self.sliceDuration = sliceDuration
        self.delayBetweenSlices = delayBetweenSlices
        self.externalConcurrency = externalConcurrency
        self.externalItemsPerSlice = externalItemsPerSlice
        self.externalSliceDuration = externalSliceDuration
    }

    static func isConstrained(
        processInfo: ProcessInfoReading = RealProcessInfo()
    ) -> Bool {
        switch processInfo.thermalState {
        case .serious, .critical: return true
        default: return processInfo.isLowPowerModeEnabled
        }
    }

    static func forCurrentDevice(
        processInfo: ProcessInfoReading = RealProcessInfo()
    ) -> ShareMetadataBudget {
        switch processInfo.thermalState {
        case .critical:
            return ShareMetadataBudget(
                itemsPerSlice: minimumItemsPerSlice,
                sliceDuration: .seconds(1),
                delayBetweenSlices: .seconds(5),
                externalConcurrency: 1,
                externalItemsPerSlice: minimumItemsPerSlice,
                externalSliceDuration: .seconds(2)
            )
        case .serious:
            return ShareMetadataBudget(
                itemsPerSlice: minimumItemsPerSlice,
                sliceDuration: .seconds(1),
                delayBetweenSlices: .seconds(2),
                externalConcurrency: 2,
                externalItemsPerSlice: minimumItemsPerSlice * 2,
                externalSliceDuration: .seconds(4)
            )
        default:
            break
        }
        if processInfo.isLowPowerModeEnabled {
            return ShareMetadataBudget(
                itemsPerSlice: minimumItemsPerSlice,
                sliceDuration: .seconds(1),
                delayBetweenSlices: .seconds(2),
                externalConcurrency: 2,
                externalItemsPerSlice: minimumItemsPerSlice * 2,
                externalSliceDuration: .seconds(4)
            )
        }
        let cores = max(1, processInfo.activeProcessorCount)
        let items = min(maximumItemsPerSlice, max(minimumItemsPerSlice, cores * 4))
        return ShareMetadataBudget(
            itemsPerSlice: items,
            sliceDuration: .seconds(2),
            delayBetweenSlices: .milliseconds(300)
        )
    }

    /// Measure only local and artwork work; provider latency says nothing about device
    /// capacity. An empty queue is not evidence of spare capacity.
    func adjusted(after observed: Duration, saturated: Bool) -> ShareMetadataBudget {
        var next = self
        if observed > sliceDuration {
            next.itemsPerSlice = max(
                Self.minimumItemsPerSlice,
                itemsPerSlice / 2
            )
        } else if observed < sliceDuration / 2, saturated {
            next.itemsPerSlice = min(
                Self.maximumItemsPerSlice,
                max(itemsPerSlice + 1, itemsPerSlice * 5 / 4)
            )
        }
        return next
    }
}

struct ShareMetadataCapacitySample: Sendable, Equatable {
    var elapsed: Duration
    var saturated: Bool
}

protocol ProcessInfoReading: Sendable {
    var thermalState: ProcessInfo.ThermalState { get }
    var isLowPowerModeEnabled: Bool { get }
    var activeProcessorCount: Int { get }
}

struct RealProcessInfo: ProcessInfoReading {
    var thermalState: ProcessInfo.ThermalState { ProcessInfo.processInfo.thermalState }
    var isLowPowerModeEnabled: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
    var activeProcessorCount: Int { ProcessInfo.processInfo.activeProcessorCount }
}

#if DEBUG
extension ShareMetadataBudget {
    static func testing(
        items: Int,
        sliceDuration: Duration,
        delayBetweenSlices: Duration = .zero,
        externalConcurrency: Int = 1,
        externalItemsPerSlice: Int? = nil,
        externalSliceDuration: Duration? = nil
    ) -> ShareMetadataBudget {
        ShareMetadataBudget(
            itemsPerSlice: items,
            sliceDuration: sliceDuration,
            delayBetweenSlices: delayBetweenSlices,
            externalConcurrency: externalConcurrency,
            externalItemsPerSlice: externalItemsPerSlice ?? items,
            externalSliceDuration: externalSliceDuration ?? sliceDuration
        )
    }
}
#endif
