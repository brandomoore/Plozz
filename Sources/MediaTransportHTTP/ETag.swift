import Foundation

/// A weak ETag can cover byte-different representations, so it cannot establish that ranges belong
/// to the same bytes.
public struct ETag: Hashable, Sendable {
    public let opaqueTag: String
    public let isWeak: Bool

    public let rawValue: String

    public init?(headerValue raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        var remainder = Substring(trimmed)
        var weak = false
        if remainder.hasPrefix("W/") {
            weak = true
            remainder = remainder.dropFirst(2)
        }

        guard remainder.count >= 2,
              remainder.first == "\"",
              remainder.last == "\"" else {
            return nil
        }
        let inner = remainder.dropFirst().dropLast()
        guard inner.unicodeScalars.allSatisfy({ scalar in
            scalar.value == 0x21
                || (0x23...0x7E).contains(scalar.value)
                || scalar.value >= 0x80
        }) else {
            return nil
        }

        self.opaqueTag = String(inner)
        self.isWeak = weak
        self.rawValue = trimmed
    }

    public var isValidStrongValidator: Bool { !isWeak }
}
