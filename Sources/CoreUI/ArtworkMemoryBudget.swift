import Foundation

struct ArtworkMemoryBudget: Equatable {
    let decodedBytes: Int
    let compositeBytes: Int
    let indicatorBytes: Int
    let compositeCount: Int

    static let current = ArtworkMemoryBudget(physicalMemory: ProcessInfo.processInfo.physicalMemory)

    init(physicalMemory: UInt64) {
        if physicalMemory >= 2_560 << 20 {
            decodedBytes = 192 << 20
            compositeBytes = 128 << 20
            indicatorBytes = 96 << 20
            compositeCount = 96
        } else {
            decodedBytes = 96 << 20
            compositeBytes = 24 << 20
            indicatorBytes = 24 << 20
            compositeCount = 64
        }
    }
}
