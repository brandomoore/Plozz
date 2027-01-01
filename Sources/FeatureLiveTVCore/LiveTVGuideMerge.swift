import Foundation

extension LiveTVProgram {
    static func guideOrder(_ lhs: LiveTVProgram, _ rhs: LiveTVProgram) -> Bool {
        lhs.start == rhs.start ? lhs.id < rhs.id : lhs.start < rhs.start
    }

    static func mergingGuide(
        _ programs: [LiveTVProgram],
        incoming: [LiveTVProgram],
        replacing replaced: Set<String>,
        from: Date,
        to: Date
    ) -> [LiveTVProgram]? {
        var latest: [String: LiveTVProgram] = [:]
        latest.reserveCapacity(incoming.count)
        for program in incoming { latest[program.id] = program }
        let added = latest.values.sorted(by: guideOrder)

        var kept: [LiveTVProgram] = []
        kept.reserveCapacity(programs.count + added.count)
        var removed: [LiveTVProgram] = []
        var isOrdered = true
        for (index, program) in programs.enumerated() {
            if index > 0, !guideOrder(programs[index - 1], program) { isOrdered = false }
            let inWindow = replaced.contains(program.channelID) && program.end > from && program.start < to
            if inWindow || latest[program.id] != nil {
                removed.append(program)
            } else {
                kept.append(program)
            }
        }
        if isOrdered, removed == added { return nil }
        guard isOrdered else { return (kept + added).sorted(by: guideOrder) }

        var merged: [LiveTVProgram] = []
        merged.reserveCapacity(kept.count + added.count)
        var keptIndex = 0
        var addedIndex = 0
        while keptIndex < kept.count, addedIndex < added.count {
            if guideOrder(added[addedIndex], kept[keptIndex]) {
                merged.append(added[addedIndex]); addedIndex += 1
            } else {
                merged.append(kept[keptIndex]); keptIndex += 1
            }
        }
        merged.append(contentsOf: kept[keptIndex...])
        merged.append(contentsOf: added[addedIndex...])
        return merged
    }
}
