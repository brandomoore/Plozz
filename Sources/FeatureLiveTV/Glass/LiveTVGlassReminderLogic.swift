#if os(tvOS)
import Foundation
import FeatureLiveTVCore

enum LiveTVReminderSetupControl: Hashable, CaseIterable, Sendable {
    case when, then, turnOn, notNow

    enum Direction: Equatable, Sendable { case up, down, left, right }

    func move(_ direction: Direction) -> Self {
        switch (self, direction) {
        case (.then, .up): .when
        case (.turnOn, .up), (.notNow, .up): .then
        case (.when, .down): .then
        case (.then, .down): .turnOn
        case (.turnOn, .right): .notNow
        case (.notNow, .left): .turnOn
        default: self
        }
    }

    static let initial = Self.turnOn

    var accessibilityIdentifier: String {
        switch self {
        case .when: "live-tv-reminder-when"
        case .then: "live-tv-reminder-then"
        case .turnOn: "live-tv-reminder-turn-on"
        case .notNow: "live-tv-reminder-not-now"
        }
    }
}

enum LiveTVReminderText {
    static func leadResource(_ lead: LiveTVReminders.Lead) -> LocalizedStringResource {
        switch lead {
        case .atStart: "When it starts"
        case .oneMinute: "1 min before"
        case .twoMinutes: "2 min before"
        case .fiveMinutes: "5 min before"
        case .tenMinutes: "10 min before"
        }
    }

    static func actionResource(_ action: LiveTVReminders.Action) -> LocalizedStringResource {
        switch action {
        case .showBanner: "Show a banner"
        case .switchToChannel: "Switch to the channel"
        }
    }

    static func lead(_ lead: LiveTVReminders.Lead) -> String {
        LiveTVDisplayText.resolve(leadResource(lead), locale: .current)
    }

    static func action(_ action: LiveTVReminders.Action) -> String {
        LiveTVDisplayText.resolve(actionResource(action), locale: .current)
    }
}

struct LiveTVReminderToast: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case set, moved, removed }
    var kind: Kind
    var title: String
    var time: String?

    static func make(
        for change: LiveTVReminders.Change, entry: LiveTVReminders.Entry,
        locale: Locale = .current, timeZone: TimeZone = .current
    ) -> Self {
        let time = entry.start.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone))
        switch change {
        case .set: return Self(kind: .set, title: entry.title, time: time)
        case .moved: return Self(kind: .moved, title: entry.title, time: time)
        case .removed: return Self(kind: .removed, title: entry.title, time: nil)
        }
    }

    var icon: String { kind == .removed ? "bell.slash" : "bell.fill" }

    var text: LocalizedStringResource {
        switch kind {
        case .set: "Reminder set · \(title) · \(time ?? "")"
        case .moved: "Reminder moved · \(title) · \(time ?? "")"
        case .removed: "Reminder removed · \(title)"
        }
    }

    var plainText: String { LiveTVDisplayText.resolve(text, locale: .current) }
}
#endif
