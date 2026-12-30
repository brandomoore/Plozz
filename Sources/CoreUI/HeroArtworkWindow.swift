import Foundation

public enum HeroArtworkWindow {
    private static let offsets = [0, 1, -1, 2, -2]

    public static func indices(count: Int, centeredAt index: Int) -> [Int] {
        guard count > 0 else { return [] }
        let center = min(max(index, 0), count - 1)
        var seen = Set<Int>()
        return offsets.compactMap { offset in
            let candidate = (center + offset + count) % count
            return seen.insert(candidate).inserted ? candidate : nil
        }
    }
}

public enum HeroPreviewWarmOrder {
    public static func indices(count: Int, centeredAt index: Int) -> [Int] {
        guard count > 0 else { return [] }
        let center = min(max(index, 0), count - 1)
        var result = [center]
        var seen: Set<Int> = [center]
        var distance = 1
        while result.count < count {
            for offset in [distance, -distance] {
                let candidate = (center + offset + count) % count
                if seen.insert(candidate).inserted {
                    result.append(candidate)
                    if result.count == count { return result }
                }
            }
            distance += 1
        }
        return result
    }
}
