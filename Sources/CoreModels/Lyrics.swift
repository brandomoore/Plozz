import Foundation

// MARK: - Lyrics (additive, non-breaking)

public struct LyricLine: Codable, Hashable, Sendable {
    public var text: String
    public var start: TimeInterval?

    public init(text: String, start: TimeInterval? = nil) {
        self.text = text
        self.start = start
    }
}

public enum LyricsSource: String, Codable, Hashable, Sendable {
    case jellyfin
    case emby
    case plex
    case lrclib

    public var displayName: String {
        switch self {
        case .jellyfin: return "Jellyfin"
        case .emby: return "Emby"
        case .plex: return "Plex"
        case .lrclib: return "LRCLIB"
        }
    }
}

public struct Lyrics: Codable, Hashable, Sendable {
    public var lines: [LyricLine]
    public var source: LyricsSource?

    public init(lines: [LyricLine], source: LyricsSource? = nil) {
        self.lines = lines
        self.source = source
    }

    public var isSynced: Bool { lines.contains { $0.start != nil } }

    public func activeLineIndex(at elapsed: TimeInterval) -> Int? {
        lines.lastIndex { line in
            guard let start = line.start else { return false }
            return start <= elapsed + 0.3
        }
    }

    public var isEmpty: Bool { lines.allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty } }

    public func taggingSource(_ source: LyricsSource) -> Lyrics {
        var copy = self
        copy.source = source
        return copy
    }

    public init(plainText: String) {
        let lines = plainText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { LyricLine(text: $0.trimmingCharacters(in: .whitespaces)) }
        self.init(lines: lines)
    }

    /// A leading bracket can start either a Plex JSON array or an LRC timestamp or tag, so it
    /// cannot select the JSON parser alone.
    public init?(plexLyricsText text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed: Lyrics?
        if trimmed.hasPrefix("{") {
            parsed = Lyrics(plexTimedJSON: text)
        } else {
            parsed = Lyrics(plexTimedJSON: text) ?? Lyrics(lrc: text) ?? Lyrics(plainText: text)
        }
        guard let parsed, !parsed.isEmpty else { return nil }
        self = parsed
    }

    public init?(plexTimedJSON json: String) {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data),
              let rawLines = Self.findLyricLineArray(in: root),
              !rawLines.isEmpty else {
            return nil
        }

        var parsed: [LyricLine] = []
        var sawTimestamp = false
        for object in rawLines {
            let text = Self.plexLineText(from: object)
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            var start: TimeInterval?
            if let ms = Self.number(object["startOffset"]) {
                start = ms / 1000
                sawTimestamp = true
            }
            parsed.append(LyricLine(text: text, start: start))
        }

        guard !parsed.isEmpty else { return nil }
        if sawTimestamp {
            parsed.sort { ($0.start ?? 0) < ($1.start ?? 0) }
        }
        self.init(lines: parsed)
    }

    private static func findLyricLineArray(in node: Any) -> [[String: Any]]? {
        if let array = node as? [[String: Any]],
           array.contains(where: { $0["Span"] != nil || ($0["startOffset"] != nil && $0["text"] != nil) }) {
            return array
        }
        if let dict = node as? [String: Any] {
            for value in dict.values {
                if let found = findLyricLineArray(in: value) { return found }
            }
        }
        if let array = node as? [Any] {
            for value in array {
                if let found = findLyricLineArray(in: value) { return found }
            }
        }
        return nil
    }

    private static func plexLineText(from object: [String: Any]) -> String {
        if let spans = object["Span"] as? [[String: Any]] {
            return spans.compactMap { $0["text"] as? String }.joined()
        }
        return (object["text"] as? String) ?? ""
    }

    private static func number(_ value: Any?) -> Double? {
        switch value {
        case let double as Double: return double
        case let int as Int: return Double(int)
        case let string as String: return Double(string)
        default: return nil
        }
    }

    public init?(lrc: String) {
        // Whitespace trimming leaves the byte order mark on some Plex sidecars, hiding the
        // first timestamp.
        let trimmed = lrc
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var parsed: [LyricLine] = []
        var sawTimestamp = false

        for raw in trimmed
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            let (stamps, text) = Self.parseLRCLine(line)
            if stamps.isEmpty {
                if !Self.isMetadataTag(line) {
                    parsed.append(LyricLine(text: line))
                }
            } else {
                sawTimestamp = true
                for stamp in stamps {
                    parsed.append(LyricLine(text: text, start: stamp))
                }
            }
        }

        guard !parsed.isEmpty else { return nil }
        if sawTimestamp {
            parsed.sort { ($0.start ?? 0) < ($1.start ?? 0) }
        }
        self.init(lines: parsed)
    }

    private static func parseLRCLine(_ line: String) -> (stamps: [TimeInterval], text: String) {
        var stamps: [TimeInterval] = []
        var rest = Substring(line)
        while rest.first == "[" {
            guard let close = rest.firstIndex(of: "]") else { break }
            let inner = rest[rest.index(after: rest.startIndex)..<close]
            if let seconds = parseLRCTimestamp(String(inner)) {
                stamps.append(seconds)
            } else {
                break
            }
            rest = rest[rest.index(after: close)...]
        }
        return (stamps, String(rest).trimmingCharacters(in: .whitespaces))
    }

    private static func parseLRCTimestamp(_ text: String) -> TimeInterval? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard parts.allSatisfy({ Double($0.replacingOccurrences(of: ",", with: ".")) != nil }) else { return nil }
        let values = parts.map { Double($0.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        switch values.count {
        case 2: return values[0] * 60 + values[1]
        case 3: return values[0] * 3600 + values[1] * 60 + values[2]
        default: return nil
        }
    }

    private static func isMetadataTag(_ line: String) -> Bool {
        guard line.first == "[", line.last == "]" else { return false }
        let inner = line.dropFirst().dropLast()
        guard let colon = inner.firstIndex(of: ":") else { return false }
        let key = inner[inner.startIndex..<colon]
        return key.allSatisfy { $0.isLetter }
    }
}
