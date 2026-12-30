import Foundation

public enum SkipInterval: Int, Codable, CaseIterable, Hashable, Sendable {
    case one = 1
    case three = 3
    case five = 5
    case ten = 10
    case fifteen = 15
    case thirty = 30
    case sixty = 60

    public var seconds: TimeInterval { TimeInterval(rawValue) }

    public var title: String {   // l10n:content — formatted by Duration, not translated
        title(locale: .current)
    }

    public func title(locale: Locale) -> String {
        Duration.seconds(rawValue).formatted(
            .units(allowed: [.seconds], width: .abbreviated)
                .locale(locale)
        )
    }

    public var forwardSymbol: String {
        Self.numberedSymbols.contains(rawValue) ? "goforward.\(rawValue)" : "goforward"
    }

    public var backwardSymbol: String {
        Self.numberedSymbols.contains(rawValue) ? "gobackward.\(rawValue)" : "gobackward"
    }

    private static let numberedSymbols: Set<Int> = [5, 10, 15, 30, 45, 60, 75, 90]
}
