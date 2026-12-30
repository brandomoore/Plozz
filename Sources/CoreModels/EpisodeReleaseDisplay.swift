import Foundation

public struct EpisodeReleaseDisplay: Equatable, Sendable {
    public var badge: LocalizedStringResource?
    public var numberLabel: String?  // l10n:content — formatted numbering scheme, not prose copy
    public var dateLabel: String?  // l10n:content — DateFormatter output, already locale-aware
    public var title: String?  // l10n:content — server-provided episode title
    public var isExpectedNotGuaranteed: Bool

    public init(
        badge: LocalizedStringResource? = nil,
        numberLabel: String? = nil,
        dateLabel: String? = nil,
        title: String? = nil,  // l10n:content — server-provided episode title
        isExpectedNotGuaranteed: Bool = false
    ) {
        self.badge = badge
        self.numberLabel = numberLabel
        self.dateLabel = dateLabel
        self.title = title
        self.isExpectedNotGuaranteed = isExpectedNotGuaranteed
    }

    public var summaryLineParts: (badge: LocalizedStringResource?, numberLabel: String?, dateLabel: String?) {
        (badge, numberLabel, dateLabel)
    }

    public static func make(
        for state: EpisodeReleaseState,
        spoilersEnabled: Bool,
        locale: Locale = .autoupdatingCurrent,
        timeZone: TimeZone = .current,
        now: Date = Date()
    ) -> EpisodeReleaseDisplay {
        guard let upcoming = state.upcomingEpisode else {
            return EpisodeReleaseDisplay()
        }
        let number = numberLabel(for: upcoming)
        let date = dateLabel(for: upcoming, locale: locale, timeZone: timeZone)
        let title = spoilersEnabled ? nil : upcoming.title?.nonBlank

        switch state {
        case .upcoming:
            return EpisodeReleaseDisplay(
                badge: LocalizedStringResource(
                    "episodeRelease.badge.upcoming",
                    defaultValue: "Airing soon",
                    comment: "Badge shown on an episode that is scheduled but hasn't aired yet."
                ),
                numberLabel: number, dateLabel: date,
                title: title, isExpectedNotGuaranteed: true)
        case .airedGracePeriod:
            return EpisodeReleaseDisplay(
                badge: LocalizedStringResource(
                    "episodeRelease.badge.airedGracePeriod",
                    defaultValue: "Aired today",
                    comment: "Badge shown on an episode that aired earlier today but may not be in the library yet."
                ),
                numberLabel: number, dateLabel: date,
                title: title, isExpectedNotGuaranteed: true)
        case .airedMissing:
            return EpisodeReleaseDisplay(
                badge: LocalizedStringResource(
                    "episodeRelease.badge.airedMissing",
                    defaultValue: "Not in your library",
                    comment: "Badge shown on an episode that has aired but has not appeared in the library."
                ),
                numberLabel: number, dateLabel: date,
                title: title, isExpectedNotGuaranteed: true)
        case .requested:
            return EpisodeReleaseDisplay(
                badge: LocalizedStringResource(
                    "episodeRelease.badge.requested",
                    defaultValue: "Requested",
                    comment: "Badge shown on an episode that has been requested via Seerr/Overseerr."
                ),
                numberLabel: number, dateLabel: date,
                title: title, isExpectedNotGuaranteed: false)
        case .present:
            return EpisodeReleaseDisplay()
        }
    }

    static func numberLabel(for upcoming: UpcomingEpisode) -> String? {  // l10n:content — formatted numbering scheme, not prose copy
        if let season = upcoming.seasonNumber, let episode = upcoming.episodeNumber {
            return "S\(season) E\(episode)"
        }
        if let absolute = upcoming.absoluteEpisodeNumber {
            return "Ep \(absolute)"
        }
        return nil
    }

    static func dateLabel(for upcoming: UpcomingEpisode, locale: Locale, timeZone: TimeZone) -> String {  // l10n:content — DateFormatter output, already locale-aware
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        switch upcoming.datePrecision {
        case .dateAndTime:
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
        case .dateOnly:
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
        }
        return formatter.string(from: upcoming.airDate)
    }
}

private extension String {
    var nonBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
