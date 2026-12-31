import Foundation

public enum SubtitleCueParser {
    public static func textFromASSPacket(_ packet: String, header: String) -> SubtitleText { // l10n:content — provider ASS script header and event, not UI copy
        let fields = packet.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
        guard fields.count == 9 else { return SubtitleText("") }
        return SubtitleMarkup.parseASS(String(fields[8]), playResolution: SubtitleMarkup.playResolution(in: header.components(separatedBy: .newlines)))
    }

    public static func parse(
        _ text: String,
        id: Int = 0,
        language: String? = nil,
        title: String? = nil,  // l10n:content — subtitle track/file-derived label, not our copy
        sourceTrackID: Int? = nil,
        isForced: Bool = false,
        isHearingImpaired: Bool = false
    ) -> SubtitleCueStream {
        let unified = normalizeLineEndings(text)
        let format = detectFormat(unified)
        let cues = format.isASSFamily ? parseASSCues(unified) : parseCuesNormalized(unified, format: format)
        let metadata = SubtitleStreamMetadata(
            format: format,
            language: language,
            title: title,
            sourceTrackID: sourceTrackID ?? id,
            isForced: isForced,
            isHearingImpaired: isHearingImpaired
        )
        return SubtitleCueStream(id: id, metadata: metadata, cues: cues)
    }

    public static func parseCues(_ text: String) -> [SubtitleCue] {
        let unified = normalizeLineEndings(text)
        let format = detectFormat(unified)
        return format.isASSFamily
            ? parseASSCues(unified)
            : parseCuesNormalized(unified, format: format)
    }

    // MARK: - Byte decoding

    public static func decodeText(_ data: Data, language: String? = nil) -> String? {
        guard !data.isEmpty else { return nil }
        if data.starts(with: [0xEF, 0xBB, 0xBF]),
           let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let utf16 = String(data: data, encoding: .utf16) { return utf16 }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        // A few stray bytes can invalidate an otherwise UTF-8 file. Falling straight back
        // to CP1252 corrupts every valid multibyte character.
        if looksLikeUTF8(data) { return String(decoding: data, as: UTF8.self) }
        let isoGreek = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.isoLatinGreek.rawValue)
        ))
        switch LanguageMatch.normalized(language) {
        case "el":
            return decodeGreek(data, isoGreek: isoGreek)
        case "ru", "uk", "bg", "be", "mk":
            if let text = String(data: data, encoding: .windowsCP1251) { return text }
        case nil, "und":
            let detected = NSString.stringEncoding(
                for: data, encodingOptions: nil, convertedString: nil, usedLossyConversion: nil
            )
            let encoding = String.Encoding(rawValue: detected)
            if encoding == .windowsCP1253 || encoding == isoGreek {
                return decodeGreek(data, isoGreek: isoGreek)
            }
            if encoding == .windowsCP1251 { return String(data: data, encoding: encoding) }
        default:
            break
        }
        for encoding: String.Encoding in [.windowsCP1252, .isoLatin1] {
            if let decoded = String(data: data, encoding: encoding) { return decoded }
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func decodeGreek(_ data: Data, isoGreek: String.Encoding) -> String? {
        // ISO-8859-7 uses B6 for Ά; Windows-1253 decodes it as a paragraph sign.
        let iso = data.contains(0xB6) && !data.contains { (0x80...0x9F).contains($0) }
        return String(data: data, encoding: iso ? isoGreek : .windowsCP1253)
            ?? String(data: data, encoding: iso ? .windowsCP1253 : isoGreek)
    }

    private static func looksLikeUTF8(_ data: Data) -> Bool {
        var index = 0
        let bytes = [UInt8](data)
        let count = bytes.count
        var multibyte = 0
        var invalid = 0
        while index < count {
            let b = bytes[index]
            if b < 0x80 { index += 1; continue }
            let need: Int
            if b & 0xE0 == 0xC0 { need = 1 }
            else if b & 0xF0 == 0xE0 { need = 2 }
            else if b & 0xF8 == 0xF0 { need = 3 }
            else { invalid += 1; index += 1; continue }
            var ok = true
            for k in 1...need {
                let j = index + k
                if j >= count || bytes[j] & 0xC0 != 0x80 { ok = false; break }
            }
            if ok { multibyte += 1; index += need + 1 }
            else { invalid += 1; index += 1 }
        }
        return multibyte > 0 && invalid <= max(2, count / 100)
    }

    // MARK: - Format detection

    private static func detectFormat(_ unified: String) -> SubtitleFormat {
        let head = unified.drop(while: { $0 == "\u{FEFF}" || $0 == "\n" || $0 == " " || $0 == "\t" })
        if head.hasPrefix("WEBVTT") { return .webVTT }
        if head.hasPrefix("[Script Info]") || head.hasPrefix("[V4") || head.hasPrefix("[Events]") {
            return unified.contains("[V4 Styles]") && !unified.contains("[V4+ Styles]") ? .ssa : .ass
        }
        return .srt
    }

    // MARK: - Cue parsing

    private static func normalizeLineEndings(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func parseCuesNormalized(_ unified: String, format: SubtitleFormat) -> [SubtitleCue] {
        let blocks = unified
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .components(separatedBy: "\n\n")

        var parsed: [(start: Double, end: Double, text: SubtitleText)] = []
        var styles = format == .webVTT ? WebVTTColorStyles() : nil
        var sawCue = false
        var readingStyle = false

        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let firstWord = lines.first?.trimmingCharacters(in: .whitespaces).uppercased() ?? ""
            if firstWord.hasPrefix("NOTE") || firstWord.hasPrefix("STYLE") || firstWord.hasPrefix("REGION") {
                readingStyle = firstWord == "STYLE" && !sawCue && styles != nil
                if readingStyle {
                    styles?.append(lines.dropFirst().joined(separator: "\n"))
                }
                continue
            }
            if readingStyle, !block.contains("-->") {
                styles?.append(block)
                continue
            }
            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            sawCue = true
            readingStyle = false

            guard let timing = parseTimingLine(lines[timingIndex]) else { continue }
            guard timing.end > timing.start else { continue }

            let textLines = lines[(timingIndex + 1)...]
            let raw = textLines.joined(separator: "\n")
            let cleaned = SubtitleMarkup.parseSubRip(raw, webVTTStyles: styles)
            guard !cleaned.string.isEmpty else { continue }

            var body = cleaned
            if let layout = timing.layout { body.layout = layout }
            parsed.append((timing.start, timing.end, body))
        }

        let sorted = parsed.sorted { $0.start < $1.start }
        return sorted.enumerated().map { index, cue in
            SubtitleCue(id: index, start: cue.start, end: cue.end, body: .text(cue.text))
        }
    }

    // MARK: - Timing line

    private struct Timing {
        var start: Double
        var end: Double
        var layout: SubtitleCueLayout?
    }

    private static func parseTimingLine(_ line: String) -> Timing? {
        guard let arrowRange = line.range(of: "-->") else { return nil }
        let startToken = line[..<arrowRange.lowerBound].trimmingCharacters(in: .whitespaces)
        let afterArrow = line[arrowRange.upperBound...].trimmingCharacters(in: .whitespaces)

        let afterParts = afterArrow.split { $0 == " " || $0 == "\t" }
        guard let endToken = afterParts.first.map(String.init) else { return nil }
        guard let start = parseTimestamp(startToken), let end = parseTimestamp(endToken) else { return nil }

        return Timing(start: start, end: end, layout: parseCueSettings(afterParts.dropFirst()))
    }

    private static func parseTimestamp(_ token: String) -> Double? {
        let cleaned = token.replacingOccurrences(of: ",", with: ".")
        let dotSplit = cleaned.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let hms = dotSplit[0].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard hms.count == 2 || hms.count == 3 else { return nil }

        let hours: Int
        let minutes: Int
        let seconds: Int
        if hms.count == 3 {
            guard let h = Int(hms[0]), let m = Int(hms[1]), let s = Int(hms[2]) else { return nil }
            hours = h; minutes = m; seconds = s
        } else {
            guard let m = Int(hms[0]), let s = Int(hms[1]) else { return nil }
            hours = 0; minutes = m; seconds = s
        }
        guard minutes < 60, seconds < 60 else { return nil }

        var fraction = 0.0
        if dotSplit.count == 2, !dotSplit[1].isEmpty {
            let ms = dotSplit[1].prefix(while: \.isNumber)
            if let value = Double(ms) {
                fraction = value / pow(10.0, Double(ms.count))
            }
        }
        return Double(hours * 3600 + minutes * 60 + seconds) + fraction
    }

    // MARK: - WebVTT cue settings → layout

    private static func parseCueSettings(_ settings: ArraySlice<Substring>) -> SubtitleCueLayout? {
        guard !settings.isEmpty else { return nil }

        var horizontal: SubtitleAlignment.Horizontal = .center
        var verticalPercent: Double?      // 0 = top, 100 = bottom
        var positionPercent: Double?      // 0 = left, 100 = right
        var sawPlacement = false

        for token in settings {
            let pair = token.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            let key = pair[0].lowercased()
            let value = String(pair[1])
            switch key {
            case "align":
                switch value.lowercased() {
                case "start", "left": horizontal = .leading
                case "end", "right": horizontal = .trailing
                default: horizontal = .center
                }
            case "line":
                if let pct = percentValue(value) { verticalPercent = pct; sawPlacement = true }
            case "position":
                if let pct = percentValue(value) { positionPercent = pct; sawPlacement = true }
            default:
                break
            }
        }

        guard sawPlacement else { return nil }

        let vertical: SubtitleAlignment.Vertical
        switch verticalPercent {
        case .some(let p) where p <= 33: vertical = .top
        case .some(let p) where p < 66: vertical = .middle
        default: vertical = .bottom
        }

        let alignment = SubtitleAlignment(vertical: vertical, horizontal: horizontal)
        let anchor: CGPoint?
        if let x = positionPercent, let y = verticalPercent {
            anchor = CGPoint(x: x / 100, y: y / 100)
        } else {
            anchor = nil
        }
        return SubtitleCueLayout(alignment: alignment, anchor: anchor, isSourcePositioned: true)
    }

    private static func percentValue(_ value: String) -> Double? {
        let trimmed = value.hasSuffix("%") ? String(value.dropLast()) : value
        // A WebVTT line value without a percent sign is a line number, not a percentage.
        guard value.hasSuffix("%"), let pct = Double(trimmed) else { return nil }
        return min(max(pct, 0), 100)
    }

    // MARK: - ASS / SSA events

    private static func parseASSCues(_ unified: String) -> [SubtitleCue] {
        let clean = unified.replacingOccurrences(of: "\u{FEFF}", with: "")
        let lines = clean.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        let playResolution = SubtitleMarkup.playResolution(in: lines)
        var startIdx = 1, endIdx = 2, textIdx = 9
        var inEvents = false
        var parsed: [(start: Double, end: Double, text: SubtitleText)] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                inEvents = trimmed.caseInsensitiveCompare("[Events]") == .orderedSame
                continue
            }
            guard inEvents, let colon = trimmed.firstIndex(of: ":") else { continue }
            let descriptor = trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let payload = String(trimmed[trimmed.index(after: colon)...])

            if descriptor == "format" {
                let cols = payload.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                if let i = cols.firstIndex(of: "start") { startIdx = i }
                if let i = cols.firstIndex(of: "end") { endIdx = i }
                if let i = cols.firstIndex(of: "text") { textIdx = i }
                continue
            }
            guard descriptor == "dialogue" else { continue }

            let fields = payload.split(separator: ",", maxSplits: textIdx,
                                       omittingEmptySubsequences: false).map(String.init)
            guard fields.count > textIdx,
                  let start = parseASSTimestamp(fields[startIdx]),
                  let end = parseASSTimestamp(fields[endIdx]),
                  end > start else { continue }

            let body = cleanASSText(fields[textIdx], playResolution: playResolution)
            guard !body.string.isEmpty else { continue }
            parsed.append((start, end, body))
        }

        let sorted = parsed.sorted { $0.start < $1.start }
        return sorted.enumerated().map { index, cue in
            SubtitleCue(id: index, start: cue.start, end: cue.end, body: .text(cue.text))
        }
    }

    /// ASS timestamps use centiseconds, not milliseconds.
    private static func parseASSTimestamp(_ token: String) -> Double? {
        let parts = token.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard parts.count == 3,
              let h = Double(parts[0]),
              let m = Double(parts[1]),
              let s = Double(parts[2]),
              m < 60, s < 60 else { return nil }
        return h * 3600 + m * 60 + s
    }

    private static func cleanASSText(_ raw: String, playResolution: CGSize) -> SubtitleText {
        SubtitleMarkup.parseASS(raw, playResolution: playResolution)
    }
}

private extension SubtitleAlignment {
    init(vertical: Vertical, horizontal: Horizontal) {
        switch (vertical, horizontal) {
        case (.top, .leading): self = .topLeft
        case (.top, .center): self = .topCenter
        case (.top, .trailing): self = .topRight
        case (.middle, .leading): self = .middleLeft
        case (.middle, .center): self = .middleCenter
        case (.middle, .trailing): self = .middleRight
        case (.bottom, .leading): self = .bottomLeft
        case (.bottom, .center): self = .bottomCenter
        case (.bottom, .trailing): self = .bottomRight
        }
    }
}
