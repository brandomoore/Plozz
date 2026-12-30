import CoreModels
import Foundation
import MediaTransportCore

public struct FTPListing: Equatable, Sendable {
    public let name: String
    public let kind: RemoteFileEntryKind
    public let size: Int64?
    public let modifiedAt: Date?

    public init(name: String, kind: RemoteFileEntryKind, size: Int64?, modifiedAt: Date?) {
        self.name = name
        self.kind = kind
        self.size = size
        self.modifiedAt = modifiedAt
    }
}

public enum FTPListParser {
    // MARK: MLSD (RFC 3659)

    public static func parseMLSD(_ text: String) -> [FTPListing] {
        lines(of: text).compactMap { parseMLSDLine($0) }
    }

    static func parseMLSDLine(_ line: String) -> FTPListing? {
        guard let spaceIndex = line.firstIndex(of: " ") else { return nil }
        let factsPart = line[..<spaceIndex]
        let name = String(line[line.index(after: spaceIndex)...])
        guard !name.isEmpty, name != ".", name != ".." else { return nil }

        var facts: [String: String] = [:]
        for fact in factsPart.split(separator: ";") {
            let pair = fact.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            facts[pair[0].lowercased()] = String(pair[1])
        }

        let type = facts["type"]?.lowercased() ?? ""
        let kind: RemoteFileEntryKind
        switch type {
        case "file":
            kind = .file
        case "dir":
            kind = .directory
        case "cdir", "pdir":
            return nil // current/parent directory markers
        default:
            return nil
        }

        let size = facts["size"].flatMap { Int64($0) }
        let modifiedAt = facts["modify"].flatMap { parseMLSDTimestamp($0) }
        return FTPListing(
            name: name,
            kind: kind,
            size: kind == .directory ? nil : size,
            modifiedAt: modifiedAt
        )
    }

    public static func parseMLSDTimestamp(_ value: String) -> Date? {
        let digits = value.split(separator: ".").first.map(String.init) ?? value
        guard digits.count == 14, digits.allSatisfy(\.isNumber) else { return nil }
        var components = DateComponents()
        func intAt(_ start: Int, _ len: Int) -> Int? {
            let s = digits.index(digits.startIndex, offsetBy: start)
            let e = digits.index(s, offsetBy: len)
            return Int(digits[s..<e])
        }
        components.year = intAt(0, 4)
        components.month = intAt(4, 2)
        components.day = intAt(6, 2)
        components.hour = intAt(8, 2)
        components.minute = intAt(10, 2)
        components.second = intAt(12, 2)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: components)
    }

    // MARK: LIST fallbacks

    public static func parseLIST(_ text: String) -> [FTPListing] {
        lines(of: text).compactMap { line in
            parseUnixLine(line) ?? parseDOSLine(line)
        }
    }

    static func parseUnixLine(_ line: String) -> FTPListing? {
        guard let first = line.first, "-dl".contains(first) else { return nil }
        let fields = line.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count >= 9 else { return nil }
        let kind: RemoteFileEntryKind
        switch first {
        case "d": kind = .directory
        case "l": return nil // symlink — skip for scanning
        default: kind = .file
        }
        let nameFields = fields[8...]
        var name = nameFields.joined(separator: " ")
        if kind == .directory {
            if name == "." || name == ".." { return nil }
        }
        if let arrow = name.range(of: " -> ") {
            name = String(name[..<arrow.lowerBound])
        }
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let size = kind == .file ? Int64(fields[4]) : nil
        return FTPListing(name: name, kind: kind, size: size, modifiedAt: nil)
    }

    static func parseDOSLine(_ line: String) -> FTPListing? {
        let fields = line.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count >= 4 else { return nil }
        let isDir = fields[2].uppercased() == "<DIR>"
        let size = isDir ? nil : Int64(fields[2])
        guard isDir || size != nil else { return nil }
        let nameStartIndex = 3
        let name = fields[nameStartIndex...].joined(separator: " ")
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        return FTPListing(
            name: name,
            kind: isDir ? .directory : .file,
            size: size,
            modifiedAt: nil
        )
    }

    private static func lines(of text: String) -> [String] {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
    }
}
