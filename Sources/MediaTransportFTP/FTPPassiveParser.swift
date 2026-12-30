import Foundation

/// PASV can advertise an unreachable private address behind NAT. Use only its port and connect to
/// the control host.
public struct FTPPassivePort: Equatable, Sendable {
    public let advertisedIPv4: String?
    public let port: Int

    public init(advertisedIPv4: String?, port: Int) {
        self.advertisedIPv4 = advertisedIPv4
        self.port = port
    }
}

public enum FTPPassiveParser {
    public static func parsePASV(_ text: String) throws -> FTPPassivePort {
        guard let open = text.firstIndex(of: "("),
              let close = text.firstIndex(of: ")"),
              open < close else {
            throw FTPProtocolError.malformedPassiveResponse
        }
        let inner = text[text.index(after: open)..<close]
        let parts = inner.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard parts.count == 6 else {
            throw FTPProtocolError.malformedPassiveResponse
        }
        let numbers = parts.map { Int($0) }
        guard numbers.allSatisfy({ $0 != nil && (0...255).contains($0!) }),
              let p1 = numbers[4], let p2 = numbers[5] else {
            throw FTPProtocolError.malformedPassiveResponse
        }
        let host = parts[0...3].joined(separator: ".")
        return FTPPassivePort(advertisedIPv4: host, port: p1 * 256 + p2)
    }

    public static func parseEPSV(_ text: String) throws -> FTPPassivePort {
        guard let open = text.firstIndex(of: "("),
              let close = text.lastIndex(of: ")"),
              open < close else {
            throw FTPProtocolError.malformedPassiveResponse
        }
        let inner = String(text[text.index(after: open)..<close])
        guard let delimiter = inner.first else {
            throw FTPProtocolError.malformedPassiveResponse
        }
        let fields = inner.split(separator: delimiter, omittingEmptySubsequences: false)
        let nonEmpty = fields.filter { !$0.isEmpty }
        guard nonEmpty.count == 1, let port = Int(nonEmpty[0]),
              (1...65_535).contains(port) else {
            throw FTPProtocolError.malformedPassiveResponse
        }
        return FTPPassivePort(advertisedIPv4: nil, port: port)
    }
}
