import CoreModels
import Foundation

public struct LiveTVEventSlot: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        case idle
        case active(title: String, start: Date?)
    }

    public let state: State
    public let end: Date?
    public init(state: State, end: Date? = nil) { self.state = state; self.end = end }

    public var isIdle: Bool { state == .idle }
    public var title: String? { if case let .active(title, _) = state { title } else { nil } }
    public var start: Date? { if case let .active(_, start) = state { start } else { nil } }

    public static let defaultDuration: TimeInterval = 3 * 3_600
}

public enum LiveTVEventSlotClassifier {
    public static let filterName = "\u{1}plozz.events"

    public static func classify(
        name: String, groups: [String], timeZone: TimeZone = .current, reference: Date = Date()
    ) -> LiveTVEventSlot? {
        let text = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard isEventSlot(name: name, groups: groups) else { return nil }
        if idlePhrase.matches(text) || hasEndedStatusPrefix(text) { return LiveTVEventSlot(state: .idle) }
        let parsed = title(in: text, timeZone: timeZone, reference: reference)
        guard let title = parsed.title, !title.isEmpty, !bareSlotTitle.matches(title) else { return LiveTVEventSlot(state: .idle) }
        let end = parsed.start.flatMap { start in
            statedEnd(in: text, timeZone: timeZone).flatMap { $0 > start && $0.timeIntervalSince(start) <= longestEvent ? $0 : nil }
        }
        return LiveTVEventSlot(state: .active(title: title, start: parsed.start), end: end)
    }

    private static let longestEvent: TimeInterval = 4 * 24 * 3_600

    private static func statedEnd(in text: String, timeZone: TimeZone) -> Date? {
        guard let range = text.range(
            of: #"\b(?:stop|end):\s*\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}(?::\d{2})?"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return date(from: String(text[range]), timeZone: timeZone)
    }

    private static let endedStatusPrefixes: Set<String> = [
        "end", "ended", "finished", "fin", "terminé", "termine", "terminado", "finalizado", "beendet", "finito", "offline", "off air"
    ]

    private static func hasEndedStatusPrefix(_ text: String) -> Bool {
        let segments = text.split(separator: "|")
        guard segments.count >= 2 else { return false }
        let first = segments[0].trimmingCharacters(in: .whitespaces).lowercased()
        if endedStatusPrefixes.contains(first) { return true }
        for seg in segments.dropFirst() {
            let trimmed = seg.trimmingCharacters(in: .whitespaces).lowercased()
            if let word = trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init),
               word == "ended" || word == "finished" || word == "finalizado" || word == "terminé" {
                return true
            }
        }
        return false
    }

    private static let idlePhrase = LiveTVNameRegex(
        #"\bNO\s+(?:LIVE\s+|SCHEDULED\s+)?EVENTS?(?:\s+(?:STREAMING|SCHEDULED))?\b|\bSIN\s+EVENTO\b|\bAUCUN\s+[EÉ]V[EÉ]NEMENT\b|\bKEIN\s+EVENT\b|\bOFF[\s-]?AIR\b"#,
        caseInsensitive: true
    )

    private static let bareSlotTitle = LiveTVNameRegex(
        #"^(?:(?:psc\s+)?(?:event|match|ppv|game|stream|slot|live)\s*#?\d+|(?:4k|uhd|fhd|hd|sd|\d{1,3})\s*[-–]?|(?:teams\s+tbd|tbd\s+vs\.?\s+tbd)(?:\s*\([^)]*\))?)$"#,
        caseInsensitive: true
    )

    public static func isEventSlot(name: String, groups: [String]) -> Bool {
        eventName.matches(name) || numberedSlot.matches(name) || groups.contains(where: isEventGroup) && !isPlainChannelName(name)
    }

    private static func isPlainChannelName(_ name: String) -> Bool {
        let text = IPTVChannelName.foldingSuperscripts(name).trimmingCharacters(in: .whitespaces)
        guard !text.hasPrefix(":"), !text.hasSuffix(":"), !text.contains("|"), !text.contains(" : "),
              !slotSign.matches(text), !IPTVChannelName.looksLikeEvent(text), !idlePhrase.matches(text) else { return false }
        return IPTVChannelName.split(text).name.count(where: \.isLetter) >= 2
    }

    private static let slotSign = LiveTVNameRegex(
        #"(?<![\w/])#?\d{1,3}(?![\w/])|\b(?:EVENTS?|PPV|MATCH|GAME|SLOT|STREAM|TBD|TBA|START:|STOP:)(?!\w)|\d{4}-\d{2}"#, caseInsensitive: true)

    private static let eventName = LiveTVNameRegex(
        #"\(\d{4}-\d{2}-\d{2} \d{2}:\d{2}(?::\d{2})?\)|NO EVENT STREAMING|\bPPV EVENT\b|\bSPORTS PACK\b"#, caseInsensitive: true
    )

    public static func isNumberedLiveEventSlot(name: String) -> Bool { numberedSlot.matches(name) }

    private static let numberedSlot = LiveTVNameRegex(#"\bLIVE EVENTS?\s+\d{1,2}\b"#, caseInsensitive: true)

    static func isCandidate(name: String, groups: [String], groupIsEvent: (String) -> Bool) -> Bool {
        groups.contains(where: groupIsEvent) || mentionsEvent(name) || mentionsStamp(name)
    }

    static func mentionsStamp(_ name: String) -> Bool {
        var matched = 0
        for byte in name.utf8 {
            let fits = switch matched {
            case 0: byte == 0x28
            case 5: byte == 0x2D
            default: byte >= 0x30 && byte <= 0x39
            }
            matched = fits ? matched + 1 : (byte == 0x28 ? 1 : 0)
            if matched == 6 { return true }
        }
        return false
    }

    private static let eventWord: [UInt8] = Array("EVENT".utf8)

    private static func mentionsEvent(_ name: String) -> Bool {
        var matched = 0
        for byte in name.utf8 {
            let upper = byte >= 97 && byte <= 122 ? byte - 32 : byte
            if upper == eventWord[matched] {
                matched += 1
                if matched == eventWord.count { return true }
            } else {
                matched = upper == eventWord[0] ? 1 : 0
            }
        }
        return false
    }

    static func isEventGroup(_ group: String) -> Bool {
        let tokens = IPTVChannelName.foldingSuperscripts(group).uppercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if tokens.contains("PPV") { return true }
        if tokens.contains("EVENT") || tokens.contains("EVENTS") {
            let label = group.split(separator: "|").last.map(String.init) ?? group
            let parts = label.uppercased().replacingOccurrences(of: " AND ", with: "&").split(whereSeparator: { "&/,+".contains($0) })
            return parts.allSatisfy { $0.contains("EVENT") }
        }
        let phrase = tokens.joined(separator: " ")
        return eventPackPhrases.contains { phrase.contains($0) }
    }

    private static let eventPackPhrases = ["SUPER SPORTS PACK", "LIVE EVENTS", "MARCH MADNESS"]

    private static let stampPattern = #"\s*\((\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})(?::(\d{2}))?\)\s*$"#
    private static let trailingSlotPattern = #"\s+:[^:|]*?\s+\d{1,3}\s*$"#
    private static let brandPrefixPattern = #"^[A-Za-z0-9+]{2,16}:\s+"#

    private static let atStartPattern = #"\s+@\s+([A-Za-z]{3})[a-z]*\.?\s+(\d{1,2})\s+(\d{1,2}):(\d{2})(?:\s*([AaPp][Mm]))?\s*$"#
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    private static func title(in name: String, timeZone: TimeZone, reference: Date) -> (title: String?, start: Date?) {
        var text = name
        var start: Date?
        var hasStamp = false
        if let range = text.range(of: stampPattern, options: .regularExpression) {
            hasStamp = true
            start = date(from: String(text[range]), timeZone: timeZone)
            text.removeSubrange(range)
        }
        text = text.trimmingCharacters(in: .whitespaces)
        var title: String
        if let bar = text.firstIndex(of: "|") {
            title = String(text[text.index(after: bar)...]).trimmingCharacters(in: .whitespaces)
            if start == nil {
                if let range = title.range(of: isoAtStartPattern, options: .regularExpression),
                   let parsed = isoStart(String(title[range]), timeZone: timeZone) {
                    start = parsed
                    title.removeSubrange(range)
                    title = title.trimmingCharacters(in: .whitespaces)
                } else if let range = title.range(of: atStartPattern, options: .regularExpression),
                          let parsed = atStart(String(title[range]), timeZone: timeZone, reference: reference) {
                    start = parsed
                    title.removeSubrange(range)
                    title = title.trimmingCharacters(in: .whitespaces)
                } else {
                    start = embeddedStart(in: text, timeZone: timeZone, reference: reference)
                }
            }
        } else if text.hasPrefix(":") {
            return (nil, start)
        } else {
            if let range = text.range(of: trailingSlotPattern, options: .regularExpression) { text.removeSubrange(range) }
            var hasAtStart = false
            if let range = text.range(of: isoAtStartPattern, options: .regularExpression),
               let parsed = isoStart(String(text[range]), timeZone: timeZone) {
                hasAtStart = true
                start = parsed
                text.removeSubrange(range)
            } else if let range = text.range(of: atStartPattern, options: .regularExpression),
               let parsed = atStart(String(text[range]), timeZone: timeZone, reference: reference) {
                hasAtStart = true
                start = parsed
                text.removeSubrange(range)
            } else if start == nil, let parsed = embeddedStart(in: text, timeZone: timeZone, reference: reference) {
                hasAtStart = true
                start = parsed
            }
            if let colon = text.range(of: " : ") {
                title = String(text[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else if hasStamp || hasAtStart {
                title = text
            } else if IPTVChannelName.looksLikeEvent(text) {
                title = text
            } else {
                return (nil, start)
            }
        }
        let untimed = title.replacingOccurrences(
            of: #"\s*\b(?:start|stop|end):\s*\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}(?::\d{2})?"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
        if untimed.isEmpty, !title.isEmpty, let bar = text.firstIndex(of: "|") {
            let head = text[..<bar].trimmingCharacters(in: .whitespaces)
            title = slotSign.matches(head) ? "" : head
        } else {
            title = untimed
        }
        if let range = title.range(of: brandPrefixPattern, options: .regularExpression) { title.removeSubrange(range) }
        title = withoutDuplicateParenthetical(title)
        return (title.isEmpty ? nil : title, start)
    }

    public static func service(in name: String) -> String? {
        let text = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let range = text.range(of: trailingSlotPattern, options: .regularExpression) {
            let service = text[range].trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            return service.isEmpty ? nil : service
        }
        if let range = text.range(of: #"^(?:(?:\([A-Z]{2}\)|[A-Z]{2}) )?\(([^)]+? \d{1,3})\) \|"#, options: .regularExpression) {
            let match = text[range]
            guard let open = match.lastIndex(of: "(") else { return nil }
            let inner = match[match.index(after: open)...].prefix(while: { $0 != ")" })
            return inner.isEmpty ? nil : String(inner)
        }
        return nil
    }

    private static func atStart(_ text: String, timeZone: TimeZone, reference: Date) -> Date? {
        let parts = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard parts.count >= 4, let month = months.firstIndex(of: String(parts[0].lowercased().prefix(3))),
              let day = Int(parts[1]), var hour = Int(parts[2]), let minute = Int(parts[3]),
              (1...31).contains(day), (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        if parts.count >= 5 {
            if (1...12).contains(hour) {
                hour = hour % 12 + (parts[4].lowercased() == "pm" ? 12 : 0)
            } else if (13...23).contains(hour) {
            } else {
                return nil
            }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let year = calendar.component(.year, from: reference)
        let candidates = [year - 1, year, year + 1].compactMap {
            calendar.date(from: DateComponents(year: $0, month: month + 1, day: day, hour: hour, minute: minute))
        }
        return candidates.min { abs($0.timeIntervalSince(reference)) < abs($1.timeIntervalSince(reference)) }
    }

    private static func withoutDuplicateParenthetical(_ title: String) -> String {
        guard title.hasSuffix(")"), let open = title.lastIndex(of: "("), open > title.startIndex else { return title }
        let head = title[..<open].trimmingCharacters(in: .whitespaces)
        let inner = title[title.index(after: open)..<title.index(before: title.endIndex)]
        return head == inner ? head : title
    }

    private static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: pattern, options: options) }
        catch { preconditionFailure("Invalid regex: \(error)") }
    }

    private static let isoAtStartPattern = #"\s+@\s+(\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?Z?)\b"#
    private static let pipeNumericDateRegex = regex(
        #"\|\s*(\d{2}-\d{2}-\d{4}|\d{4}-\d{2}-\d{2})\s*\|\s*(\d{1,2}):(\d{2})\s*\(([A-Z]{2,5})\)"#
    )
    private static let pipeWeekdayDateRegex = regex(
        #"\|\s*(?:[^|]*-\s*)?(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)\s+(\d{1,2})(?:st|nd|rd|th)?\s+([A-Za-z]{3})\s+(\d{1,2}):(\d{2})(?::\d{2})?(?:\s*([AaPp][Mm]))?(?:\s+([A-Z]{2,5}|[+-]\d{2}))?\b"#,
        options: [.caseInsensitive]
    )
    private static let pipeWeekdayMonthFirstRegex = regex(
        #"\|\s*(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)\s+([A-Za-z]{3})\s+(\d{1,2})(?:st|nd|rd|th)?\s+(\d{1,2}):(\d{2})(?::\d{2})?\s*([AaPp][Mm])?"#,
        options: [.caseInsensitive]
    )
    private static let pipeUSDateRegex = regex(
        #"\|\s*(\d{2})-(\d{2})-(\d{4})\s+(\d{1,2}):(\d{2})\s*([AaPp][Mm])?"#,
        options: [.caseInsensitive]
    )
    private static let pipeParenISORegex = regex(
        #"\|\s*(\d{4})-(\d{2})-(\d{2})\s+(\d{1,2}):(\d{2}):(\d{2})\s*([AaPp][Mm])?\)"#,
        options: [.caseInsensitive]
    )
    private static let startStopISORegex = regex(
        #"\bstart:\s*(\d{4})-(\d{2})-(\d{2})\s+(\d{2}):(\d{2})(?::\d{2})?\b"#,
        options: [.caseInsensitive]
    )
    private static let parenDotMDRegex = regex(
        #"\((\d{1,2})\.(\d{1,2})\s+(\d{1,2}):(\d{2})(?:\s*([AaPp][Mm]))?(?:\s+([A-Z]{2,5}))?\)"#,
        options: [.caseInsensitive]
    )
    private static let slashUKDateRegex = regex(
        #"//\s*(UK|ET|US|GMT|UTC)?\s*(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)\s+(\d{1,2})\s+([A-Za-z]{3})\s+(\d{1,2}):(\d{2})\s*([AaPp][Mm])?"#,
        options: [.caseInsensitive]
    )
    private static let trailingDayMonthTimeRegex = regex(
        #"(?:-\s*|\s)(\d{2})/(\d{2})\s+(\d{2}):(\d{2})\s*$"#
    )
    private static let titleYearRegex = regex(#"\b(202\d)\b"#)

    private static let tzOffsets: [String: Int] = [
        "UTC": 0, "GMT": 0, "WET": 0, "BST": 3_600, "WEST": 3_600, "CET": 3_600, "CEST": 7_200, "EET": 7_200, "EEST": 10_800,
        "EST": -18_000, "EDT": -14_400, "CST": -21_600, "CDT": -18_000,
        "MST": -25_200, "MDT": -21_600, "PST": -28_800, "PDT": -25_200,
        "AST": -14_400, "ADT": -10_800, "NST": -12_600, "NDT": -9_000, "AEST": 36_000, "AEDT": 39_600
    ]
    private static let tzPlaces: [String: String] = [
        "ET": "America/New_York", "CT": "America/Chicago", "MT": "America/Denver", "PT": "America/Los_Angeles", "UK": "Europe/London"
    ]

    private static func namedTimeZone(_ token: String) -> TimeZone? {
        let upper = token.uppercased()
        if let place = tzPlaces[upper] { return TimeZone(identifier: place) }
        return tzOffsets[upper].flatMap { TimeZone(secondsFromGMT: $0) }
    }

    private static func isoStart(_ raw: String, timeZone: TimeZone) -> Date? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
        if trimmed.contains("T") {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: trimmed) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: trimmed)
        }
        return date(from: trimmed, timeZone: timeZone)
    }

    private static func resolveHour(_ rawHour: Int, ampm: String?) -> Int? {
        guard (0...23).contains(rawHour) else { return nil }
        guard let ampm, !ampm.isEmpty else { return rawHour }
        if (1...12).contains(rawHour) {
            return rawHour % 12 + (ampm.lowercased() == "pm" ? 12 : 0)
        }
        return (13...23).contains(rawHour) ? rawHour : nil
    }

    private static func resolveTimeZone(_ token: String?, fallback: TimeZone) -> TimeZone {
        guard let token, !token.isEmpty else { return fallback }
        if let tz = namedTimeZone(token) { return tz }
        if (token.hasPrefix("+") || token.hasPrefix("-")), let hours = Int(token),
           let tz = TimeZone(secondsFromGMT: hours * 3_600) { return tz }
        return fallback
    }

    private static func nearestDate(month: Int, day: Int, hour: Int, minute: Int, preferredYear: Int?, timeZone: TimeZone, reference: Date) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        if let preferredYear, preferredYear < 2090 {
            return cal.date(from: DateComponents(year: preferredYear, month: month, day: day, hour: hour, minute: minute))
        }
        let year = cal.component(.year, from: reference)
        let candidates = [year - 1, year, year + 1].compactMap {
            cal.date(from: DateComponents(year: $0, month: month, day: day, hour: hour, minute: minute))
        }
        return candidates.min { abs($0.timeIntervalSince(reference)) < abs($1.timeIntervalSince(reference)) }
    }

    private static func embeddedStart(in text: String, timeZone: TimeZone, reference: Date) -> Date? {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        func group(_ m: NSTextCheckingResult, _ idx: Int) -> String? {
            guard idx < m.numberOfRanges, m.range(at: idx).location != NSNotFound else { return nil }
            return ns.substring(with: m.range(at: idx))
        }
        if let m = pipeNumericDateRegex.firstMatch(in: text, range: full) {
            let dateStr = ns.substring(with: m.range(at: 1))
            guard let hour = Int(ns.substring(with: m.range(at: 2))),
                  let minute = Int(ns.substring(with: m.range(at: 3))),
                  let tz = namedTimeZone(ns.substring(with: m.range(at: 4))) else { return nil }
            let parts = dateStr.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            let (year, month, day) = parts[0] > 31 ? (parts[0], parts[1], parts[2]) : (parts[2], parts[1], parts[0])
            guard year < 2090, (1...12).contains(month), (1...31).contains(day) else { return nil }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))
        }
        if let m = pipeParenISORegex.firstMatch(in: text, range: full),
           let year = Int(ns.substring(with: m.range(at: 1))), year < 2090,
           let month = Int(ns.substring(with: m.range(at: 2))),
           let day = Int(ns.substring(with: m.range(at: 3))),
           let rawHour = Int(ns.substring(with: m.range(at: 4))),
           let minute = Int(ns.substring(with: m.range(at: 5))),
           let hour = resolveHour(rawHour, ampm: group(m, 7)) {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))
        }
        if let m = startStopISORegex.firstMatch(in: text, range: full),
           let year = Int(ns.substring(with: m.range(at: 1))), year < 2090,
           let month = Int(ns.substring(with: m.range(at: 2))),
           let day = Int(ns.substring(with: m.range(at: 3))),
           let hour = Int(ns.substring(with: m.range(at: 4))),
           let minute = Int(ns.substring(with: m.range(at: 5))) {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))
        }
        if let m = pipeUSDateRegex.firstMatch(in: text, range: full),
           let a = Int(ns.substring(with: m.range(at: 1))),
           let b = Int(ns.substring(with: m.range(at: 2))),
           let year = Int(ns.substring(with: m.range(at: 3))), year < 2090,
           let rawHour = Int(ns.substring(with: m.range(at: 4))),
           let minute = Int(ns.substring(with: m.range(at: 5))),
           let hour = resolveHour(rawHour, ampm: group(m, 6)) {
            let (month, day) = a > 12 ? (b, a) : (a, b)
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))
        }
        let preferredYear = titleYearRegex.firstMatch(in: text, range: full).flatMap { Int(ns.substring(with: $0.range(at: 1))) }
        if let m = pipeWeekdayDateRegex.firstMatch(in: text, range: full),
           let day = Int(ns.substring(with: m.range(at: 1))),
           let month = months.firstIndex(of: ns.substring(with: m.range(at: 2)).lowercased()),
           let rawHour = Int(ns.substring(with: m.range(at: 3))),
           let minute = Int(ns.substring(with: m.range(at: 4))),
           let hour = resolveHour(rawHour, ampm: group(m, 5)) {
            let tz = resolveTimeZone(group(m, 6), fallback: timeZone)
            return nearestDate(month: month + 1, day: day, hour: hour, minute: minute, preferredYear: preferredYear, timeZone: tz, reference: reference)
        }
        if let m = pipeWeekdayMonthFirstRegex.firstMatch(in: text, range: full),
           let month = months.firstIndex(of: ns.substring(with: m.range(at: 1)).lowercased()),
           let day = Int(ns.substring(with: m.range(at: 2))),
           let rawHour = Int(ns.substring(with: m.range(at: 3))),
           let minute = Int(ns.substring(with: m.range(at: 4))),
           let hour = resolveHour(rawHour, ampm: group(m, 5)) {
            return nearestDate(month: month + 1, day: day, hour: hour, minute: minute, preferredYear: preferredYear, timeZone: timeZone, reference: reference)
        }
        if let m = parenDotMDRegex.firstMatch(in: text, range: full),
           let month = Int(ns.substring(with: m.range(at: 1))),
           let day = Int(ns.substring(with: m.range(at: 2))),
           let rawHour = Int(ns.substring(with: m.range(at: 3))),
           let minute = Int(ns.substring(with: m.range(at: 4))),
           let hour = resolveHour(rawHour, ampm: group(m, 5)) {
            let tz = resolveTimeZone(group(m, 6), fallback: timeZone)
            return nearestDate(month: month, day: day, hour: hour, minute: minute, preferredYear: preferredYear, timeZone: tz, reference: reference)
        }
        if let m = slashUKDateRegex.firstMatch(in: text, range: full),
           let day = Int(ns.substring(with: m.range(at: 2))),
           let month = months.firstIndex(of: ns.substring(with: m.range(at: 3)).lowercased()),
           let rawHour = Int(ns.substring(with: m.range(at: 4))),
           let minute = Int(ns.substring(with: m.range(at: 5))),
           let hour = resolveHour(rawHour, ampm: group(m, 6)) {
            let tz = resolveTimeZone(group(m, 1), fallback: TimeZone(secondsFromGMT: 0) ?? timeZone)
            return nearestDate(month: month + 1, day: day, hour: hour, minute: minute, preferredYear: preferredYear, timeZone: tz, reference: reference)
        }
        if let m = trailingDayMonthTimeRegex.firstMatch(in: text, range: full),
           let day = Int(ns.substring(with: m.range(at: 1))),
           let month = Int(ns.substring(with: m.range(at: 2))),
           let hour = Int(ns.substring(with: m.range(at: 3))),
           let minute = Int(ns.substring(with: m.range(at: 4))) {
            return nearestDate(month: month, day: day, hour: hour, minute: minute, preferredYear: preferredYear, timeZone: timeZone, reference: reference)
        }
        return nil
    }

    private static func date(from stamp: String, timeZone: TimeZone) -> Date? {
        let numbers = stamp.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count == 5 || numbers.count == 6, numbers[0] < 2090 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(
            year: numbers[0], month: numbers[1], day: numbers[2],
            hour: numbers[3], minute: numbers[4], second: numbers.count == 6 ? numbers[5] : 0))
    }
}

public enum LiveTVEventTimeZoneInference {
    public struct Result: Equatable, Sendable {
        public let timeZone: TimeZone
        public let abbreviation: String
        public let matches: Int
        public let samples: Int
    }

    public static let minimumSamples = 5
    public static let agreement = 0.8

    public static func infer(from names: some Sequence<String>) -> Result? {
        var tally: [String: (matches: Int, samples: Int)] = [:]
        for name in names {
            guard let sample = sample(in: name) else { continue }
            var entry = tally[sample.zone, default: (0, 0)]
            entry.samples += 1
            if sample.matches { entry.matches += 1 }
            tally[sample.zone] = entry
        }
        let best = tally
            .filter { $0.value.samples >= minimumSamples && Double($0.value.matches) >= agreement * Double($0.value.samples) }
            .max { ($0.value.matches, $1.key) < ($1.value.matches, $0.key) }
        guard let best, let identifier = zoneIdentifiers[best.key], let timeZone = TimeZone(identifier: identifier) else { return nil }
        return Result(timeZone: timeZone, abbreviation: best.key, matches: best.value.matches, samples: best.value.samples)
    }

    private static let zoneIdentifiers = [
        "ET": "America/New_York", "EST": "America/New_York", "EDT": "America/New_York",
        "CT": "America/Chicago", "CST": "America/Chicago", "CDT": "America/Chicago",
        "MT": "America/Denver", "MST": "America/Denver", "MDT": "America/Denver",
        "PT": "America/Los_Angeles", "PST": "America/Los_Angeles", "PDT": "America/Los_Angeles",
        "AST": "America/Halifax", "GMT": "UTC", "UTC": "UTC"
    ]

    private static let stampPattern = #"\((\d{4})-\d{2}-\d{2} (\d{2}):(\d{2})(?::\d{2})?\)\s*$"#
    private static let namedTimePattern = #"\b(\d{1,2})(?::(\d{2}))?\s?([AaPp][Mm])?\s+(ET|EST|EDT|CT|CST|CDT|MT|MST|MDT|PT|PST|PDT|AST|GMT|UTC)\b"#

    private static func sample(in name: String) -> (zone: String, matches: Bool)? {
        guard let stampRange = name.range(of: stampPattern, options: .regularExpression) else { return nil }
        let stamp = name[stampRange].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard stamp.count >= 5, stamp[0] < 2090 else { return nil }
        let title = name[..<stampRange.lowerBound]
        guard let namedRange = title.range(of: namedTimePattern, options: .regularExpression) else { return nil }
        let words = title[namedRange].split(whereSeparator: { $0 == " " })
        guard let zoneWord = words.last else { return nil }
        let zone = canonicalZone(String(zoneWord))
        let digits = title[namedRange].dropLast(zoneWord.count).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard var hour = digits.first else { return nil }
        let minute = digits.count > 1 ? digits[1] : 0
        let lower = title[namedRange].lowercased()
        let hasMeridiem = lower.contains("am") || lower.contains("pm")
        if hasMeridiem {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (lower.contains("pm") ? 12 : 0)
        } else if digits.count < 2 || hour > 23 {
            return nil
        }
        return (zone, hour == stamp[3] && minute == stamp[4])
    }

    private static func canonicalZone(_ word: String) -> String {
        switch word {
        case "EST", "EDT": "ET"
        case "CST", "CDT": "CT"
        case "MST", "MDT": "MT"
        case "PST", "PDT": "PT"
        case "GMT": "UTC"
        default: word
        }
    }
}
