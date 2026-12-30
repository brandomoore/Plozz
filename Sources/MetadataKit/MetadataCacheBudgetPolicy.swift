import Foundation

struct MetadataCacheBudgetPolicy: Sendable {
    struct SizedEntry: Sendable, Equatable {
        let key: String
        let expires: Date
        let estimatedSize: Int
    }

    private let mapOverhead = 2

    func evictionKeys(_ entries: [SizedEntry], maxBytes: Int) -> [String] {
        guard maxBytes >= 0, !entries.isEmpty else { return [] }
        let estimatedTotal = mapOverhead + entries.reduce(0) { $0 + max(0, $1.estimatedSize) }
        guard estimatedTotal > maxBytes else { return [] }

        let oldestFirst = entries.sorted {
            $0.expires != $1.expires ? $0.expires < $1.expires : $0.key < $1.key
        }
        var running = estimatedTotal
        var evict: [String] = []
        var index = 0
        while running > maxBytes && index < oldestFirst.count {
            evict.append(oldestFirst[index].key)
            running -= max(0, oldestFirst[index].estimatedSize)
            index += 1
        }
        return evict
    }
}
