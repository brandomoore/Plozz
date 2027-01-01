import Foundation

public struct LiveTVSearchGuide: Equatable, Sendable {
    public let query: String
    public let window: LiveTVSearchWindow
    public let interval: DateInterval
    public let channelIDs: [String]
    private let firstMatch: [String: Date]
    public let programIDsByChannel: [String: Set<String>]
    public let isComplete: Bool
    public var includesNamedChannels = true
    public var namedChannelIDs: [String] = []

    public init(pending query: String, window: LiveTVSearchWindow, interval: DateInterval) {
        self.query = query
        self.window = window
        self.interval = interval
        channelIDs = []
        programIDsByChannel = [:]
        firstMatch = [:]
        isComplete = false
    }

    public init(
        programs: [LiveTVProgram], query: String, window: LiveTVSearchWindow, interval: DateInterval, now: Date
    ) {
        self.query = query
        self.window = window
        self.interval = interval
        isComplete = true
        let matchers = LiveTVSearchPhrase(query).readings.map(LiveTVProgramSearchMatcher.init)
        var firstStart: [String: Date] = [:]
        var airingNow = Set<String>()
        var order: [String] = []
        var marked: [String: Set<String>] = [:]
        for program in programs
        where program.start < interval.end && program.end > interval.start && program.end > now
            && matchers.contains(where: { $0.matchesName(program) }) {
            if marked[program.channelID] == nil { order.append(program.channelID) }
            marked[program.channelID, default: []].insert(program.id)
            if program.start <= now { airingNow.insert(program.channelID) }
            firstStart[program.channelID] = min(firstStart[program.channelID] ?? program.start, program.start)
        }
        var firstMatch = firstStart
        for id in airingNow { firstMatch[id] = .distantPast }
        self.firstMatch = firstMatch
        let position = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        channelIDs = Self.sorted(order, firstMatch: firstMatch) { position[$0] }
        programIDsByChannel = marked
    }

    public func ordered(byLineup position: (String) -> Int?) -> [String] {
        Self.sorted(channelIDs, firstMatch: firstMatch, position: position)
    }

    private static func sorted(
        _ ids: [String], firstMatch: [String: Date], position: (String) -> Int?
    ) -> [String] {
        ids.sorted { lhs, rhs in
            let left = firstMatch[lhs] ?? .distantFuture, right = firstMatch[rhs] ?? .distantFuture
            if left != right { return left < right }
            return (position(lhs) ?? .max, lhs) < (position(rhs) ?? .max, rhs)
        }
    }

    public func programIDs(on channelID: String) -> Set<String> {
        programIDsByChannel[channelID] ?? []
    }
}
