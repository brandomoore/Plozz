import Foundation

public struct LiveTVGuideSlot: Identifiable, Equatable, Sendable {
    public let program: LiveTVProgram?
    public let start: Date
    public let end: Date

    public var id: String {
        if let program {
            return "program:\(program.id):\(program.start.timeIntervalSince1970)"
        }
        return "gap:\(start.timeIntervalSince1970)"
    }
}

public enum LiveTVGuideTimeline {
    public static func slots(
        programs: [LiveTVProgram],
        from start: Date,
        to end: Date
    ) -> [LiveTVGuideSlot] {
        guard start < end else { return [] }
        var cursor = start
        var result: [LiveTVGuideSlot] = []
        let ordered = programs.sorted {
            $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start
        }
        for program in ordered where program.start < end && program.end > cursor {
            let clippedStart = max(cursor, program.start)
            let clippedEnd = min(end, program.end)
            guard clippedStart < clippedEnd else { continue }
            if clippedStart > cursor {
                result.append(LiveTVGuideSlot(program: nil, start: cursor, end: clippedStart))
            }
            result.append(LiveTVGuideSlot(program: program, start: clippedStart, end: clippedEnd))
            cursor = clippedEnd
        }
        if cursor < end {
            result.append(LiveTVGuideSlot(program: nil, start: cursor, end: end))
        }
        return result
    }

    public static func slots(
        programs: [LiveTVProgram], from start: Date, to end: Date, minimumDuration: TimeInterval,
        titleDuration: TimeInterval = 0
    ) -> [LiveTVGuideSlot] {
        absorbingSlivers(
            in: joiningShortRuns(in: slots(programs: programs, from: start, to: end), titleDuration: titleDuration),
            minimumDuration: minimumDuration)
    }

    static func joiningShortRuns(in slots: [LiveTVGuideSlot], titleDuration: TimeInterval) -> [LiveTVGuideSlot] {
        guard slots.count > 1, titleDuration > 0 else { return slots }
        func key(_ slot: LiveTVGuideSlot) -> String? {
            guard let program = slot.program, slot.end.timeIntervalSince(slot.start) < titleDuration else { return nil }
            return seriesKey(program.title)
        }
        var drawn: [LiveTVGuideSlot] = []
        var runKey: String?
        for slot in slots {
            let current = key(slot)
            if let current, let run = runKey, sameSeries(current, run), let last = drawn.last, last.end == slot.start {
                drawn[drawn.count - 1] = LiveTVGuideSlot(program: last.program, start: last.start, end: slot.end)
                continue
            }
            drawn.append(slot)
            runKey = current
        }
        return drawn
    }

    static func seriesKey(_ title: String) -> String? {
        var words = title.lowercased().replacingOccurrences(of: "&", with: " and ")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if words.first == "the" { words.removeFirst() }
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    static func sameSeries(_ lhs: String, _ rhs: String) -> Bool {
        let (a, b) = (" \(lhs) ", " \(rhs) ")
        return a.contains(b) || b.contains(a)
    }

    public static func minimumDuration(
        viewportSeconds: TimeInterval, timelineWidth: Double, minimumSlotWidth: Double
    ) -> TimeInterval {
        guard timelineWidth > 0, minimumSlotWidth > 0, viewportSeconds > 0 else { return 0 }
        return viewportSeconds * minimumSlotWidth / timelineWidth
    }

    static func absorbingSlivers(in slots: [LiveTVGuideSlot], minimumDuration: TimeInterval) -> [LiveTVGuideSlot] {
        guard slots.count > 1, minimumDuration > 0 else { return slots }
        var drawn: [LiveTVGuideSlot] = []
        var carriedStart: Date?
        for (index, slot) in slots.enumerated() {
            let current = carriedStart.map { LiveTVGuideSlot(program: slot.program, start: $0, end: slot.end) } ?? slot
            carriedStart = nil
            if current.end.timeIntervalSince(current.start) < minimumDuration {
                if current.program == nil, let last = drawn.last {
                    drawn[drawn.count - 1] = LiveTVGuideSlot(program: last.program, start: last.start, end: current.end)
                    continue
                }
                if index < slots.count - 1 {
                    carriedStart = current.start
                    continue
                }
                if let last = drawn.last {
                    drawn[drawn.count - 1] = LiveTVGuideSlot(program: last.program, start: last.start, end: current.end)
                    continue
                }
            }
            drawn.append(current)
        }
        return drawn
    }
}
