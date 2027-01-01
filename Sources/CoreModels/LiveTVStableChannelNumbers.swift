import Foundation

public struct LiveTVChannelNumberAssignment: Equatable, Hashable, Sendable {
    public let number: Int
    public let assignedAt: Int

    public init(number: Int, assignedAt: Int) {
        self.number = number
        self.assignedAt = assignedAt
    }

    fileprivate func precedes(_ other: Self) -> Bool {
        (assignedAt, number) < (other.assignedAt, other.number)
    }
}

public struct LiveTVStableChannelNumbers: Equatable, Sendable {
    public static let currentVersion = 2
    public static let maximumNumber = 99_999
    public static let maximumAssignments = 5_000
    public static let empty = LiveTVStableChannelNumbers()

    public private(set) var assignments: [String: LiveTVChannelNumberAssignment]

    public init() { assignments = [:] }

    public init(assignments: [String: LiveTVChannelNumberAssignment]) {
        var valid = assignments.filter {
            !$0.key.isEmpty && (1...Self.maximumNumber).contains($0.value.number)
        }
        if valid.count > Self.maximumAssignments {
            let kept = valid.sorted { Self.precedes($0, $1) }.prefix(Self.maximumAssignments)
            valid = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        self.assignments = Self.resolvingDuplicates(valid)
    }

    public var isEmpty: Bool { assignments.isEmpty }

    public func number(for channelID: String) -> Int? { assignments[channelID]?.number }

    public func assigning(orderedChannelIDs: [String], at date: Date) -> Self {
        guard assignments.count < Self.maximumAssignments else { return self }
        var result = self
        var next = assignments.values.reduce(0) { max($0, $1.number) } + 1
        let stamp = Int(date.timeIntervalSince1970)
        for id in orderedChannelIDs where result.assignments[id] == nil && !id.isEmpty {
            guard result.assignments.count < Self.maximumAssignments, next <= Self.maximumNumber else { break }
            result.assignments[id] = .init(number: next, assignedAt: stamp)
            next += 1
        }
        return result
    }

    public func merging(_ other: Self) -> Self {
        guard !other.isEmpty, other != self else { return self }
        return merging(assignments: other.assignments)
    }

    public func merging(assignments other: [String: LiveTVChannelNumberAssignment]) -> Self {
        guard !other.isEmpty else { return self }
        var merged = assignments
        var changed = false
        for (id, candidate) in other {
            if let existing = merged[id], !candidate.precedes(existing) { continue }
            merged[id] = candidate
            changed = true
        }
        guard changed else { return self }
        return Self(assignments: merged)
    }

    public func migratingChannelIDs(_ migration: [String: String]) -> Self {
        guard !migration.isEmpty else { return self }
        var migrated: [String: LiveTVChannelNumberAssignment] = [:]
        for (id, assignment) in assignments {
            let newID = migration[id] ?? id
            if let existing = migrated[newID], !assignment.precedes(existing) { continue }
            migrated[newID] = assignment
        }
        return Self(assignments: migrated)
    }

    private static func precedes(
        _ lhs: (key: String, value: LiveTVChannelNumberAssignment),
        _ rhs: (key: String, value: LiveTVChannelNumberAssignment)
    ) -> Bool {
        if lhs.value != rhs.value { return lhs.value.precedes(rhs.value) }
        return lhs.key < rhs.key
    }

    private static func resolvingDuplicates(
        _ assignments: [String: LiveTVChannelNumberAssignment]
    ) -> [String: LiveTVChannelNumberAssignment] {
        var holders: [Int: [(key: String, value: LiveTVChannelNumberAssignment)]] = [:]
        for entry in assignments { holders[entry.value.number, default: []].append((entry.key, entry.value)) }
        guard holders.values.contains(where: { $0.count > 1 }) else { return assignments }
        var result = assignments
        var displaced: [(key: String, value: LiveTVChannelNumberAssignment)] = []
        for group in holders.values where group.count > 1 {
            displaced += group.sorted(by: precedes).dropFirst()
        }
        var next = assignments.values.reduce(0) { max($0, $1.number) } + 1
        for entry in displaced.sorted(by: precedes) {
            guard next <= maximumNumber else { result[entry.key] = nil; continue }
            result[entry.key] = .init(number: next, assignedAt: entry.value.assignedAt)
            next += 1
        }
        return result
    }
}

extension LiveTVStableChannelNumbers: Codable {
    private enum CodingKeys: String, CodingKey { case version, ids, numbers, assignedAt }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decodeIfPresent(Int.self, forKey: .version)
        guard version == Self.currentVersion || version == 1 else {
            self.init()
            return
        }
        var ids = try container.decode([String].self, forKey: .ids)
        var numbers = try container.decode([Int].self, forKey: .numbers)
        var times = try container.decode([Int].self, forKey: .assignedAt)
        if version != 1 {
            let stored = ids
            ids = stored.compactMap(StoredChannelID.unpacked)
            guard ids.count == stored.count,
                  let expandedNumbers = Self.expanded(numbers, limit: ids.count, step: 1),
                  let expandedTimes = Self.expanded(times, limit: ids.count, step: 0) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .ids, in: container, debugDescription: "Channel number runs are malformed")
            }
            (numbers, times) = (expandedNumbers, expandedTimes)
        }
        guard ids.count == numbers.count, ids.count == times.count else {
            throw DecodingError.dataCorruptedError(
                forKey: .ids, in: container, debugDescription: "Channel number arrays differ in length")
        }
        var decoded: [String: LiveTVChannelNumberAssignment] = [:]
        for index in ids.indices {
            let candidate = LiveTVChannelNumberAssignment(number: numbers[index], assignedAt: times[index])
            if let existing = decoded[ids[index]], !candidate.precedes(existing) { continue }
            decoded[ids[index]] = candidate
        }
        self.init(assignments: decoded)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let ordered = assignments.sorted { $0.value.number < $1.value.number }
        try container.encode(Self.currentVersion, forKey: .version)
        try container.encode(ordered.map { StoredChannelID.packed($0.key) }, forKey: .ids)
        try container.encode(Self.runs(ordered.map(\.value.number), step: 1), forKey: .numbers)
        try container.encode(Self.runs(ordered.map(\.value.assignedAt), step: 0), forKey: .assignedAt)
    }

    private static func runs(_ values: [Int], step: Int) -> [Int] {
        var runs: [Int] = []
        var previous: Int?
        for value in values {
            if let previous, value == previous + step { runs[runs.count - 1] += 1 } else { runs += [value, 1] }
            previous = value
        }
        return runs
    }

    private static func expanded(_ runs: [Int], limit: Int, step: Int) -> [Int]? {
        guard runs.count.isMultiple(of: 2) else { return nil }
        var values: [Int] = []
        for index in stride(from: 0, to: runs.count, by: 2) {
            let (start, count) = (runs[index], runs[index + 1])
            guard count > 0, count <= limit - values.count, start < Int.max - limit else { return nil }
            for offset in 0..<count { values.append(start + offset * step) }
        }
        return values
    }
}

private enum StoredChannelID {
    private static let playlist = "channel-"
    private static let server = "server-channel-"
    private static let uuidDashes: Set<Int> = [8, 13, 18, 23]

    static func packed(_ id: String) -> String {
        if id.hasPrefix(server), let packed = pack(id.utf8.dropFirst(server.utf8.count), bytes: 32, dashes: []) {
            return "s" + packed
        }
        if id.hasPrefix(playlist), let packed = pack(id.utf8.dropFirst(playlist.utf8.count), bytes: 16, dashes: uuidDashes) {
            return "c" + packed
        }
        return "=" + id
    }

    static func unpacked(_ stored: String) -> String? {
        let body = String(stored.unicodeScalars.dropFirst())
        switch stored.unicodeScalars.first {
        case "=": return body
        case "s": return unpack(body, bytes: 32, dashes: []).map { server + $0 }
        case "c": return unpack(body, bytes: 16, dashes: uuidDashes).map { playlist + $0 }
        default: return nil
        }
    }

    private static func pack(_ text: Substring.UTF8View, bytes count: Int, dashes: Set<Int>) -> String? {
        guard text.count == count * 2 + dashes.count else { return nil }
        var data = Data(capacity: count)
        var high: UInt8?
        for (offset, character) in text.enumerated() {
            if dashes.contains(offset) {
                guard character == UInt8(ascii: "-") else { return nil }
                continue
            }
            let nibble: UInt8
            switch character {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): nibble = character - UInt8(ascii: "0")
            case UInt8(ascii: "a")...UInt8(ascii: "f"): nibble = character - UInt8(ascii: "a") + 10
            default: return nil
            }
            if let first = high { data.append(first << 4 | nibble); high = nil } else { high = nibble }
        }
        let characters = data.base64EncodedData().compactMap { character -> UInt8? in
            switch character {
            case UInt8(ascii: "="): nil
            case UInt8(ascii: "+"): UInt8(ascii: "-")
            case UInt8(ascii: "/"): UInt8(ascii: "_")
            default: character
            }
        }
        return String(decoding: characters, as: UTF8.self)
    }

    private static func unpack(_ text: String, bytes count: Int, dashes: Set<Int>) -> String? {
        var characters = text.utf8.map { character -> UInt8 in
            switch character {
            case UInt8(ascii: "-"): UInt8(ascii: "+")
            case UInt8(ascii: "_"): UInt8(ascii: "/")
            default: character
            }
        }
        while !characters.count.isMultiple(of: 4) { characters.append(UInt8(ascii: "=")) }
        guard let data = Data(base64Encoded: Data(characters)), data.count == count else { return nil }
        let digits = Array("0123456789abcdef".utf8)
        var result: [UInt8] = []
        for byte in data {
            for nibble in [byte >> 4, byte & 15] {
                if dashes.contains(result.count) { result.append(UInt8(ascii: "-")) }
                result.append(digits[Int(nibble)])
            }
        }
        return String(decoding: result, as: UTF8.self)
    }
}
