import Foundation

extension IPTVChannelName {
    public static func split(_ name: String) -> (name: String, tags: [IPTVChannelTag]) {
        if let result = cleanedASCII(name, splitCleaned) { return result }
        let withoutUltraBadge = name.contains("\u{1D41}\u{1D38}\u{1D40}\u{1D3F}\u{1D2C}")
            ? name.replacingOccurrences(of: " \u{1D41}\u{1D38}\u{1D40}\u{1D3F}\u{1D2C}", with: "")
            : name
        let folded = foldingSuperscripts(withoutUltraBadge)
        if folded != name, let result = cleanedASCII(folded, splitCleaned) { return result }
        var text = cleanedUnicode(folded)
        return text.withUTF8(splitCleaned)
    }

    private static func splitCleaned(_ bytes: UnsafeBufferPointer<UInt8>) -> (name: String, tags: [IPTVChannelTag]) {
        var end = bytes.count
        var descriptors: [IPTVChannelTag] = []
        while true {
            while end > 0, bytes[end - 1] == 0x20 { end -= 1 }
            var wordStart = end
            while wordStart > 0, bytes[wordStart - 1] != 0x20 { wordStart -= 1 }
            guard wordStart < end else { break }
            if wordStart > 0, let found = descriptor(in: bytes, wordStart, end) {
                descriptors.append(contentsOf: found.reversed())
                end = wordStart
            } else if wordStart > 0, let spaced = trailingSpacedFPS(bytes, wordStart, end) {
                descriptors.append(spaced.tag)
                end = spaced.newEnd
            } else if wordStart > 0, !descriptors.isEmpty, end - wordStart == 1, bytes[wordStart] == 0x26,
                      precedingWordIsDescriptor(bytes, before: wordStart) {
                end = wordStart
            } else if let trailing = trailingBracketedEnd(bytes, wordStart, end) {
                descriptors.append(contentsOf: trailing.tags.reversed())
                end = trailing.newEnd
            } else {
                if wordStart > 0, bytes[end - 1] == 0x44, hasAttachedHD(bytes, wordStart, end) {
                    descriptors.append(.hd)
                    end -= 2
                }
                break
            }
        }
        var start = 0
        var tags = parsePrefix(bytes, end: end, start: &start)
        for tag in descriptors.reversed() where !tags.contains(tag) { tags.append(tag) }
        return (String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<end]), as: UTF8.self), tags)
    }

    private static func trailingSpacedFPS(
        _ bytes: UnsafeBufferPointer<UInt8>, _ wordStart: Int, _ end: Int
    ) -> (newEnd: Int, tag: IPTVChannelTag)? {
        guard end - wordStart == 3,
              (bytes[wordStart] & 0xDF) == 0x46,
              (bytes[wordStart + 1] & 0xDF) == 0x50,
              (bytes[wordStart + 2] & 0xDF) == 0x53 else { return nil }
        var prevEnd = wordStart
        while prevEnd > 0, bytes[prevEnd - 1] == 0x20 { prevEnd -= 1 }
        var prevStart = prevEnd
        while prevStart > 0, bytes[prevStart - 1] != 0x20 { prevStart -= 1 }
        guard prevStart > 0, prevEnd > prevStart, prevEnd - prevStart <= 3 else { return nil }
        var rate = 0
        var i = prevStart
        while i < prevEnd {
            guard isDigit(bytes[i]) else { return nil }
            rate = rate * 10 + Int(bytes[i] - 0x30)
            i += 1
        }
        guard (1...240).contains(rate) else { return nil }
        return (prevStart, .fps(rate))
    }

    private static func precedingWordIsDescriptor(_ bytes: UnsafeBufferPointer<UInt8>, before index: Int) -> Bool {
        var prevEnd = index
        while prevEnd > 0, bytes[prevEnd - 1] == 0x20 { prevEnd -= 1 }
        var prevStart = prevEnd
        while prevStart > 0, bytes[prevStart - 1] != 0x20 { prevStart -= 1 }
        return prevStart > 0 && prevStart < prevEnd && descriptor(in: bytes, prevStart, prevEnd) != nil
    }

    private static func trailingBracketedEnd(
        _ bytes: UnsafeBufferPointer<UInt8>, _ wordStart: Int, _ end: Int
    ) -> (newEnd: Int, tags: [IPTVChannelTag])? {
        let close = bytes[end - 1]
        guard close == 0x29 || close == 0x5D else { return nil }
        let wantedOpen: UInt8 = close == 0x29 ? 0x28 : 0x5B
        var open = end - 2
        while open >= 0, bytes[open] != wantedOpen {
            if bytes[open] == close { return nil }
            open -= 1
        }
        guard open >= 0, bytes[open] == wantedOpen else { return nil }
        let innerStart = open + 1
        let innerEnd = end - 1
        guard innerStart < innerEnd else { return nil }
        if open > 0 {
            let innerUpper = String(decoding: bytes[innerStart..<innerEnd], as: UTF8.self)
                .trimmingCharacters(in: .whitespaces).uppercased()
            if droppedBracketAnnotations.contains(innerUpper) {
                return (open, [])
            }
        }
        guard open >= wordStart else { return nil }
        if open > wordStart, let found = descriptor(in: bytes, innerStart, innerEnd) {
            return (open, found)
        }
        let innerLen = innerEnd - innerStart
        guard close == 0x29, innerLen == 1 || innerLen == 2 else { return nil }
        var nameStart = 0
        let prefixTags = parsePrefix(bytes, end: end, start: &nameStart)
        guard !prefixTags.isEmpty, nameStart < open else { return nil }
        if innerLen == 1 {
            let marksSupplier = bytes[innerStart] == 0x52 || open > wordStart || prefixTags.contains { $0.country == "US" || $0.country == "CA" }
            return marksSupplier && (0x41...0x5A).contains(bytes[innerStart]) ? (open, []) : nil
        }
        let b0 = bytes[innerStart], b1 = bytes[innerStart + 1]
        guard b0 >= 0x41, b0 <= 0x5A, b1 >= 0x41, b1 <= 0x5A else { return nil }
        var code = UInt16(b0) << 8 | UInt16(b1)
        if code == 0x554B { code = 0x4742 }
        for tag in prefixTags {
            if let existing = tag.country ?? tag.language, pairKey(existing) == code {
                return (open, [])
            }
        }
        return nil
    }

    private static func hasAttachedHD(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> Bool {
        let suffix = end - 2
        guard suffix - start >= 5, suffix - start <= 64, bytes[suffix] == 0x48,
              bytes[suffix - 1] != 0x46, bytes[suffix - 1] != 0x55 else { return false }
        var nameStart = 0
        guard !parsePrefix(bytes, end: end, start: &nameStart).isEmpty, nameStart < start else { return false }
        let stem = bytes[start..<suffix]
        for byte in stem {
            if byte >= 0x80 {
                let word = String(decoding: stem, as: UTF8.self)
                return word.count >= 5 && word.allSatisfy(\.isLetter)
            }
            guard (0x41...0x5A).contains(byte & 0xDF) else { return false }
        }
        return true
    }

    public static func foldingSuperscripts(_ name: String) -> String {
        guard name.utf8.contains(where: { $0 >= 0x80 }) else { return name }
        var folded = String.UnicodeScalarView()
        var changed = false
        for scalar in name.unicodeScalars {
            if let ascii = superscriptASCII[scalar.value] {
                folded.append(Unicode.Scalar(ascii))
                changed = true
            } else {
                folded.append(scalar)
            }
        }
        return changed ? String(folded) : name
    }

    private static let superscriptASCII: [UInt32: UInt8] = {
        var table: [UInt32: UInt8] = [:]
        let upper: [(UInt32, Character)] = [
            (0x1D2C, "A"), (0x1D2E, "B"), (0x1D30, "D"), (0x1D31, "E"), (0x1D33, "G"), (0x1D34, "H"), (0x1D35, "I"),
            (0x1D36, "J"), (0x1D37, "K"), (0x1D38, "L"), (0x1D39, "M"), (0x1D3A, "N"), (0x1D3C, "O"), (0x1D3E, "P"),
            (0x1D3F, "R"), (0x1D40, "T"), (0x1D41, "U"), (0x2C7D, "V"), (0x1D42, "W"),
            (0x029C, "H"), (0x1D05, "D"), (0xA730, "F"), (0x1D1C, "U"), (0x1D07, "E")
        ]
        let lower: [(UInt32, Character)] = [
            (0x1D43, "a"), (0x1D47, "b"), (0x1D9C, "c"), (0x1D48, "d"), (0x1D49, "e"), (0x1DA0, "f"), (0x1D4D, "g"),
            (0x02B0, "h"), (0x2071, "i"), (0x1DA6, "i"), (0x02B2, "j"), (0x1D4F, "k"), (0x02E1, "l"), (0x1D50, "m"), (0x207F, "n"),
            (0x1D52, "o"), (0x1D56, "p"), (0x02B3, "r"), (0x02E2, "s"), (0x1D57, "t"), (0x1D58, "u"), (0x1D5B, "v"),
            (0x02B7, "w"), (0x02E3, "x"), (0x02B8, "y"), (0x1DBB, "z")
        ]
        for (value, character) in upper + lower { table[value] = character.asciiValue }
        let digits: [(UInt32, Character)] = [
            (0x2070, "0"), (0x00B9, "1"), (0x00B2, "2"), (0x00B3, "3"), (0x2074, "4"), (0x2075, "5"),
            (0x2076, "6"), (0x2077, "7"), (0x2078, "8"), (0x2079, "9"), (0x207A, "+"), (0x207B, "-"),
            (0x207D, "("), (0x207E, ")")
        ]
        for (value, character) in digits { table[value] = character.asciiValue }
        return table
    }()

    private enum Descriptor {
        case tag(IPTVChannelTag)
        case dropped
    }

    private static func packed(_ bytes: UnsafeBufferPointer<UInt8>, _ lower: Int, _ upper: Int) -> UInt64? {
        guard upper - lower <= 8 else { return nil }
        var value: UInt64 = 0
        var index = lower
        while index < upper {
            var byte = bytes[index]
            if byte >= 0x61, byte <= 0x7A { byte -= 0x20 }
            value = value << 8 | UInt64(byte)
            index += 1
        }
        return value
    }

    private static func namedDescriptor(_ key: UInt64) -> Descriptor? {
        switch key {
        case 0x4844: .tag(.hd)
        case 0x464844: .tag(.fhd)
        case 0x554844: .tag(.uhd)
        case 0x344B: .tag(.k4)
        case 0x384B: .tag(.k8)
        case 0x484452, 0x4844523130: .tag(.hdr)
        case 0x524157: .tag(.raw)
        case 0x424B, 0x4241434B5550: .tag(.backup)
        case 0x5344,
             0x48455643,
             0x48323634, 0x48323635,
             0x482E323634, 0x482E323635,
             0x564950,
             0x4C51:
            .dropped
        default: nil
        }
    }

    private static let droppedBracketAnnotations: Set<String> = [
        "NOT 24/7", "GEO-BLOCKED", "OFFLINE", "OVERLAY-SUB", "DVB-SUB", "MULTI-AUDIO", "MULTI-SUB",
        "SAT", "KABEL", "CABLE", "MOBILE", "MOBIL", "LOW BIT", "LOWBIT", "WEB 1080", "WEB 1080P", "WEB 720", "WEB 720P"
    ]

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }

    private static func descriptorPart(_ bytes: UnsafeBufferPointer<UInt8>, _ lower: Int, _ upper: Int) -> Descriptor? {
        guard upper > lower, let key = packed(bytes, lower, upper) else { return nil }
        if let named = namedDescriptor(key) { return named }
        func number(_ from: Int, _ to: Int) -> Int? {
            guard from < to, to - from <= 4 else { return nil }
            var value = 0
            var index = from
            while index < to {
                guard isDigit(bytes[index]) else { return nil }
                value = value * 10 + Int(bytes[index] - 0x30)
                index += 1
            }
            return value
        }
        let length = upper - lower
        func upperByte(_ index: Int) -> UInt8 { bytes[index] & 0xDF }
        if length >= 3, bytes[upper - 1] == 0x2B, let baseKey = packed(bytes, lower, upper - 1) {
            switch baseKey {
            case 0x4844: return .tag(.hd)
            case 0x464844: return .tag(.fhd)
            case 0x554844: return .tag(.uhd)
            case 0x344B: return .tag(.k4)
            case 0x384B: return .tag(.k8)
            default: break
            }
        }
        if length == 3, upperByte(lower) == 0x42, upperByte(lower + 1) == 0x4B, isDigit(bytes[lower + 2]) {
            return .tag(.backup)
        }
        if length >= 4, upperByte(upper - 1) == 0x53, upperByte(upper - 2) == 0x50, upperByte(upper - 3) == 0x46,
           let rate = number(lower, upper - 3), (1...240).contains(rate) {
            return .tag(.fps(rate))
        }
        if length >= 4, upperByte(upper - 1) == 0x50, let size = number(lower, upper - 1) {
            switch size {
            case 720: return .tag(.hd)
            case 1080: return .tag(.fhd)
            case 2160, 3840: return .tag(.k4)
            case 4320, 7680: return .tag(.k8)
            case 240, 360, 380, 480, 540, 576, 1440: return .dropped
            default: return nil
            }
        }
        return nil
    }

    private static func descriptor(in raw: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> [IPTVChannelTag]? {
        var lower = start
        var upper = end
        if upper - lower >= 7, raw[lower] == 0x2A, raw[upper - 1] == 0x2A {
            let inner = String(decoding: raw[(lower + 1)..<(upper - 1)], as: UTF8.self).uppercased()
            if inner == "MULTI" || inner == "MULTI-SUB" || inner == "MULTI-AUDIO" { return [] }
            return nil
        }
        while lower + 1 < upper {
            let open = raw[lower], close = raw[upper - 1]
            if (open == 0x28 && close == 0x29) || (open == 0x5B && close == 0x5D) {
                lower += 1
                upper -= 1
            } else {
                break
            }
        }
        guard upper > lower, upper - lower <= 24 else { return nil }
        switch raw[lower] & 0xDF {
        case 0x48, 0x46, 0x55, 0x52, 0x42, 0x53, 0x56, 0x4C: break
        default: guard isDigit(raw[lower]) else { return nil }
        }
        var tags: [IPTVChannelTag] = []
        var partStart = lower
        var index = lower
        while index <= upper {
            if index == upper || raw[index] == 0x2F {
                guard let part = descriptorPart(raw, partStart, index) else { return nil }
                if case let .tag(tag) = part { tags.append(tag) }
                partStart = index + 1
            }
            index += 1
        }
        return tags
    }

    static func pairKey(_ code: String) -> UInt16? {
        let bytes = Array(code.utf8)
        guard bytes.count == 2 else { return nil }
        return UInt16(bytes[0] & 0xDF) << 8 | UInt16(bytes[1] & 0xDF)
    }
    static let regionCodes: Set<UInt16> = Set(Locale.Region.isoRegions.compactMap { pairKey($0.identifier) })
    static let languageCodes: Set<UInt16> = Set(Locale.LanguageCode.isoLanguageCodes.compactMap { pairKey($0.identifier) })

    private static func parsePrefix(_ bytes: UnsafeBufferPointer<UInt8>, end: Int, start: inout Int) -> [IPTVChannelTag] {
        func isASCIIUpper(_ b: UInt8) -> Bool { b >= 0x41 && b <= 0x5A }
        func isASCIILetter(_ b: UInt8) -> Bool { (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) }
        func upperPair(_ at: Int) -> UInt16? {
            guard at + 2 <= end, isASCIIUpper(bytes[at]), isASCIIUpper(bytes[at + 1]) else { return nil }
            return UInt16(bytes[at]) << 8 | UInt16(bytes[at + 1])
        }
        func colonPair(_ at: Int) -> UInt16? {
            guard at + 3 <= end, isASCIILetter(bytes[at]), isASCIILetter(bytes[at + 1]), bytes[at + 2] == 0x3A else { return nil }
            let key = UInt16(bytes[at] & 0xDF) << 8 | UInt16(bytes[at + 1] & 0xDF)
            return key == 0x554B ? key : nil
        }
        func text(_ key: UInt16) -> String { String(decoding: [UInt8(key >> 8), UInt8(key & 0xFF)], as: UTF8.self) }
        func delimiterEnd(_ at: Int, allowSemicolon: Bool = false) -> Int? {
            var index: Int
            if at < end, bytes[at] == 0x3A {
                index = at + 1
                while index < end, bytes[index] == 0x3A { index += 1 }
            } else if allowSemicolon, at < end, bytes[at] == 0x3B {
                index = at + 1
            } else if at + 1 < end, bytes[at] == 0x20, (bytes[at + 1] == 0x7C || bytes[at + 1] == 0x3A) {
                index = at + 2
                if bytes[at + 1] == 0x3A { while index < end, bytes[index] == 0x3A { index += 1 } }
            } else {
                return nil
            }
            while index < end, bytes[index] == 0x20 { index += 1 }
            return index < end ? index : nil
        }
        let isUpperCountry = upperPair(0) != nil
        guard var country = upperPair(0) ?? colonPair(0) else { return [] }
        if country == 0x554B { country = 0x4742 }
        guard regionCodes.contains(country) else { return [] }
        if var next = delimiterEnd(2, allowSemicolon: isUpperCountry) {
            if let dupRaw = upperPair(next) ?? colonPair(next) {
                let dup = dupRaw == 0x554B ? 0x4742 : dupRaw
                if dup == country, let afterDup = delimiterEnd(next + 2) {
                    next = afterDup
                }
            }
            start = next
            return [.country(text(country))]
        }
        guard isUpperCountry, end > 3, bytes[2] == 0x20, let language = upperPair(3),
              languageCodes.contains(language), let next = delimiterEnd(5) else { return [] }
        start = next
        return [.country(text(country)), .language(text(language))]
    }
}
