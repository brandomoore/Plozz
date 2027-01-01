import Foundation

struct IPTVCopySupersession {
    private var others: [UInt64] = []
    private var lowGrade: [(id: String, copy: UInt64)] = []

    mutating func add(_ entry: IPTVRecord, isLowGrade: Bool) {
        guard let tmdb = entry.item.providerIDs["tmdb"].flatMap(UInt32.init), tmdb > 0 else { return }
        let name = entry.listingName.flatMap { IPTVTitleParser.parse($0).label } ?? entry.item.tags.joined(separator: "\u{1F}")
        let label = UInt32(truncatingIfNeeded: name.hashValue)
        let copy = UInt64(tmdb) << 32 | UInt64(label)
        if isLowGrade { lowGrade.append((entry.item.id, copy)) } else { others.append(copy) }
    }

    mutating func superseded() -> [String] {
        guard !lowGrade.isEmpty, !others.isEmpty else { return [] }
        others.sort()
        return lowGrade.filter { contains($0.copy) }.map(\.id)
    }

    private func contains(_ copy: UInt64) -> Bool {
        var low = 0, high = others.count
        while low < high {
            let middle = (low + high) / 2
            if others[middle] < copy { low = middle + 1 } else { high = middle }
        }
        return low < others.count && others[low] == copy
    }
}
