import Foundation

public enum ResumeRewindInterval: Int, Codable, CaseIterable, Hashable, Sendable {
    case off = 0
    case one = 1
    case two = 2
    case three = 3
    case four = 4
    case five = 5
    case six = 6
    case seven = 7
    case eight = 8
    case nine = 9
    case ten = 10
    case fifteen = 15
    case twenty = 20
    case twentyFive = 25
    case thirty = 30
    case fortyFive = 45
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

    public var effectDescription: LocalizedStringResource {
        guard rawValue > 0 else { return "Rewind on resume is off." }
        return "Media will resume \(rawValue) seconds earlier."
    }

    public func applied(to position: TimeInterval) -> TimeInterval {
        guard position > 0, seconds > 0 else { return position }
        return max(0, position - seconds)
    }
}
