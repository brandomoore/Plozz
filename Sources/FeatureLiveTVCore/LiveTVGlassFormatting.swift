import Foundation

public enum LiveTVGlassFormatting {
    public static func clock(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        if !formatter.dateFormat.contains("'") {
            formatter.dateFormat = formatter.dateFormat
                .replacingOccurrences(of: "a", with: "")
                .replacingOccurrences(of: "\u{202f}", with: " ")
                .trimmingCharacters(in: .whitespaces)
        }
        return formatter.string(from: date)
    }

    public static func shortCount(_ count: Int) -> String {
        let count = max(0, count)
        if count < 1_000 { return String(count) }
        if count < 100_000 {
            let tenths = count / 100
            return "\(tenths / 10).\(tenths % 10)k"
        }
        return "\(count / 1_000)k"
    }

    static func minutesLeft(_ remaining: TimeInterval) -> Int? {
        guard remaining.isFinite else { return nil }
        let minutes = Int(remaining / 60)
        return minutes > 0 ? minutes : nil
    }

    public static func leftShort(remaining: TimeInterval) -> LocalizedStringResource? {
        guard let total = minutesLeft(remaining) else { return nil }
        let hours = total / 60, minutes = total % 60
        switch (hours, minutes) {
        case (0, _):
            return LocalizedStringResource("\(minutes)m left", comment: "Very compact guide label for whole minutes remaining in the current program; keep the unit short.")
        case (_, 0):
            return LocalizedStringResource("\(hours)h left", comment: "Very compact guide label for whole hours remaining in the current program; keep the unit short.")
        default:
            return LocalizedStringResource("\(hours)h \(minutes)m left", comment: "Very compact guide label for the current program. The first count is hours remaining, the second is additional minutes. Both units need short forms.")
        }
    }

    public static func leftLong(remaining: TimeInterval) -> LocalizedStringResource? {
        guard let total = minutesLeft(remaining) else { return nil }
        let hours = total / 60, minutes = total % 60
        switch (hours, minutes) {
        case (0, _):
            return LocalizedStringResource("\(minutes) min left", comment: "Live TV channel panel. Whole minutes remaining in the current program, with an abbreviated unit.")
        case (_, 0):
            return LocalizedStringResource("\(hours) hr left", comment: "Live TV channel panel. Whole hours remaining in the current program, with an abbreviated unit.")
        default:
            return LocalizedStringResource("\(hours) hr \(minutes) min left", comment: "Live TV channel panel. The first count is hours remaining in the current program, the second is additional minutes. Both units are abbreviated.")
        }
    }
}
