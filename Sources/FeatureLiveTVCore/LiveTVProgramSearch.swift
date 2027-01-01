import Foundation

public struct LiveTVProgramSearchMatcher: Sendable {
    let tokens: [String]

    public init(_ query: String) {
        tokens = Self.words(String(query.prefix(2_048))).prefix(12).map { String($0.prefix(128)) }
    }

    public func matches(_ title: String) -> Bool {
        guard !tokens.isEmpty else { return false }
        let words = Self.words(title)
        return tokens.allSatisfy { token in words.contains { $0.hasPrefix(token) } }
    }

    public func matchesName(_ program: LiveTVProgram) -> Bool {
        guard !tokens.isEmpty else { return false }
        guard tokens.allSatisfy({ token in
            Self.mayContain(program.title, token) || (!program.subtitle.isEmpty && Self.mayContain(program.subtitle, token))
        }) else { return false }
        return matches(program.subtitle.isEmpty ? program.title : program.title + " " + program.subtitle)
    }

    public func matchesAnyField(_ program: LiveTVProgram) -> Bool {
        guard !tokens.isEmpty else { return false }
        if matchesName(program) { return true }
        guard program.details != nil else { return false }
        let fields = LiveTVProgramSearchText.fields(program)
        guard tokens.allSatisfy({ token in fields.contains { Self.mayContain($0, token) } }) else { return false }
        return matches(fields.joined(separator: " "))
    }

    private static func mayContain(_ text: String, _ token: String) -> Bool {
        let text = LiveTVProgramSearchText.joiningApostrophes(text)
        return text.range(of: token, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    static func words(_ text: String) -> [String] {
        LiveTVProgramSearchText.joiningApostrophes(text)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

struct LiveTVProgramSearchText {
    static let version = "1"

    let name: String
    let details: String

    init(_ program: LiveTVProgram) {
        name = Self.joiningApostrophes(program.title + " " + program.subtitle)
        details = Self.joiningApostrophes(Self.fields(program).dropFirst(2).joined(separator: " "))
    }

    static func fields(_ program: LiveTVProgram) -> [String] {
        var fields = [program.title, program.subtitle]
        guard let details = program.details else { return fields }
        if let description = details.description { fields.append(description) }
        if let episode = details.episode { fields.append(episode) }
        fields += details.categories
        fields += details.languages
        if let rating = details.rating { fields.append(rating) }
        return fields
    }

    static func joiningApostrophes(_ text: String) -> String {
        guard text.contains(where: { $0 == "'" || $0 == "\u{2019}" }) else { return text }
        return text.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
    }

    static func nameExpression(_ tokens: [String]) -> String { "{name} : (\(anyExpression(tokens)))" }
    static func anyExpression(_ tokens: [String]) -> String {
        tokens.map { "\"\($0.prefix(128))\"*" }.joined(separator: " AND ")
    }
}

public struct LiveTVProgramSearchResults: Sendable {
    public static let maximumLimit = 2_000

    let limit: Int
    private var heap: [LiveTVProgram] = []
    private var ids: Set<String> = []

    init(limit: Int) { self.limit = min(max(0, limit), Self.maximumLimit) }

    mutating func insert(_ program: LiveTVProgram) {
        guard limit > 0, !ids.contains(program.id) else { return }
        if heap.count < limit {
            heap.append(program)
            ids.insert(program.id)
            var child = heap.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard Self.precedes(heap[parent], heap[child]) else { break }
                heap.swapAt(parent, child)
                child = parent
            }
        } else {
            guard Self.precedes(program, heap[0]) else { return }
            ids.remove(heap[0].id)
            heap[0] = program
            ids.insert(program.id)
            var parent = 0
            while parent * 2 + 1 < heap.count {
                var child = parent * 2 + 1
                if child + 1 < heap.count, Self.precedes(heap[child], heap[child + 1]) { child += 1 }
                guard Self.precedes(heap[parent], heap[child]) else { break }
                heap.swapAt(parent, child)
                parent = child
            }
        }
    }

    var sorted: [LiveTVProgram] { heap.sorted(by: Self.precedes) }

    private static func precedes(_ lhs: LiveTVProgram, _ rhs: LiveTVProgram) -> Bool {
        lhs.start == rhs.start ? lhs.id < rhs.id : lhs.start < rhs.start
    }
}

struct LiveTVProgramSearchGroups: Sendable {
    let limit: Int
    private(set) var names: LiveTVProgramSearchResults
    private(set) var details: LiveTVProgramSearchResults

    init(limit: Int) {
        self.limit = min(max(0, limit), LiveTVProgramSearchResults.maximumLimit)
        names = LiveTVProgramSearchResults(limit: self.limit)
        details = LiveTVProgramSearchResults(limit: self.limit)
    }

    mutating func insert(_ program: LiveTVProgram, matcher: LiveTVProgramSearchMatcher) {
        if matcher.matchesName(program) { names.insert(program) } else { details.insert(program) }
    }

    mutating func formUnion(_ other: LiveTVProgramSearchGroups) {
        for program in other.names.sorted { names.insert(program) }
        for program in other.details.sorted { details.insert(program) }
    }

    var sorted: [LiveTVProgram] {
        let leading = names.sorted
        let named = Set(leading.map(\.id))
        return leading + details.sorted.filter { !named.contains($0.id) }.prefix(limit - leading.count)
    }
}

public struct LiveTVProgramSearchSections: Equatable, Sendable {
    public let onNow: [LiveTVProgram]
    public let named: [LiveTVProgram]
    public let mentioned: [LiveTVProgram]

    public init(programs: [LiveTVProgram], query: String, now: Date) {
        let matchers = LiveTVSearchPhrase(query).readings.map(LiveTVProgramSearchMatcher.init)
        var onNow: [LiveTVProgram] = []
        var named: [LiveTVProgram] = []
        var mentioned: [LiveTVProgram] = []
        var airingChannels = Set<String>()
        for program in programs {
            guard matchers.contains(where: { $0.matchesName(program) }) else {
                mentioned.append(program)
                continue
            }
            if program.start <= now, now < program.end, airingChannels.insert(program.channelID).inserted {
                onNow.append(program)
            } else {
                named.append(program)
            }
        }
        self.onNow = onNow
        self.named = named
        self.mentioned = mentioned
    }

    public var isEmpty: Bool { onNow.isEmpty && named.isEmpty && mentioned.isEmpty }
}
