import Foundation

public enum LiveTVSearchWindow: Hashable, Sendable {
    case now
    case hours(Int)
    case tonight
    case today
    case anyTime

    public static let standard = LiveTVSearchWindow.hours(3)
    public static let choices: [LiveTVSearchWindow] = [.now, .standard, .tonight, .anyTime]

    static let anyTimeDuration: TimeInterval = 28 * 86_400

    public init(hours: Int) {
        self = .hours(min(24, max(1, hours)))
    }

    public func interval(at now: Date, calendar: Calendar = .current) -> DateInterval {
        switch self {
        case .now:
            let end = LiveTVGuideClock.windowStart(for: now).addingTimeInterval(LiveTVGuideClock.slot)
            return DateInterval(start: now, end: max(end, now.addingTimeInterval(60)))
        case let .hours(count):
            let end = LiveTVGuideClock.windowStart(for: now).addingTimeInterval(TimeInterval(min(24, max(1, count))) * 3_600)
            return DateInterval(start: now, end: max(end, now.addingTimeInterval(60)))
        case .tonight:
            let day = calendar.startOfDay(for: now)
            let evening = calendar.date(byAdding: .hour, value: 18, to: day) ?? now
            let midnight = calendar.date(byAdding: .day, value: 1, to: day) ?? now.addingTimeInterval(86_400)
            return DateInterval(start: max(now, evening), end: max(midnight, now.addingTimeInterval(60)))
        case .today:
            let day = calendar.startOfDay(for: now)
            let end = calendar.date(byAdding: .day, value: 1, to: day) ?? now.addingTimeInterval(86_400)
            return DateInterval(start: now, end: max(end, now.addingTimeInterval(60)))
        case .anyTime:
            return DateInterval(start: now, duration: Self.anyTimeDuration)
        }
    }
}
