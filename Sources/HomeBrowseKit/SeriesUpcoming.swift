import Foundation
import CoreModels
import MetadataKit

public enum SeriesUpcoming {
    /// AniList uses absolute numbers while a library may restart numbering each season. Accept
    /// only numbers that continue the visible sequence rather than guessing a conversion.
    public static func placeholders(
        for seasonNumber: Int?,
        seriesID: String?,
        seriesTitle: String?,
        ownedEpisodes: [MediaItem],
        schedule: [UpcomingEpisode],
        seriesArtwork: MediaItem? = nil
    ) -> [MediaItem] {
        guard let seasonNumber else { return [] }
        let ownedNumbers = Set(ownedEpisodes.compactMap(\.episodeNumber))
        let highestOwned = ownedNumbers.max()
        return schedule
            .compactMap { episode -> (UpcomingEpisode, Int)? in
                guard let number = placedNumber(
                    for: episode,
                    seasonNumber: seasonNumber,
                    highestOwned: highestOwned
                ) else { return nil }
                return ownedNumbers.contains(number) ? nil : (episode, number)
            }
            .sorted { $0.0.airDate < $1.0.airDate }
            .enumerated()
            .map { index, pair in
                let (episode, number) = pair
                return MediaItem(
                    id: "upcoming:\(seriesID ?? "series"):s\(seasonNumber)e\(number)",
                    title: episode.title ?? "Episode \(number)",
                    kind: .episode,
                    parentTitle: seriesTitle,
                    seasonNumber: seasonNumber,
                    episodeNumber: number,
                    seriesID: seriesID,
                    backdropURL: seriesArtwork?.backdropURL ?? seriesArtwork?.heroBackdropURL,
                    fallbackArtworkURL: seriesArtwork?.fallbackArtworkURL,
                    scheduledAirDate: episode.airDate,
                    scheduledAirDateHasTime: episode.datePrecision == .dateAndTime,
                    showsScheduledReleaseTime:
                        index == 0 && episode.datePrecision == .dateAndTime
                )
            }
    }

    static func placedNumber(
        for episode: UpcomingEpisode,
        seasonNumber: Int,
        highestOwned: Int?
    ) -> Int? {
        if let providerSeason = episode.seasonNumber {
            guard providerSeason == seasonNumber, let number = episode.episodeNumber else { return nil }
            return number
        }
        guard let absolute = episode.absoluteEpisodeNumber, let highestOwned else { return nil }
        return absolute > highestOwned && absolute <= highestOwned + Self.maximumSequenceGap
            ? absolute
            : nil
    }

    static let maximumSequenceGap = 26

    public static func heroLine(for record: SeriesScheduleRecord, now: Date = Date()) -> LocalizedStringResource? {
        heroLine(nextEpisode: record.upcomingEpisode, cadence: record.cadence, schedule: record.upcomingEpisodes, now: now)
    }

    public static func heroLine(
        nextEpisode: UpcomingEpisode?,
        cadence: AirCadence?,
        schedule: [UpcomingEpisode] = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> LocalizedStringResource? {
        guard let nextEpisode else { return nil }
        let isSeasonPremiere = nextEpisode.episodeNumber == 1

        if isSeasonPremiere, isFullSeasonDrop(schedule, premiere: nextEpisode) {
            let sameYear =
                calendar.component(.year, from: nextEpisode.airDate)
                == calendar.component(.year, from: now)
            if sameYear {
                return "Full season releases \(nextEpisode.airDate, format: .dateTime.month(.abbreviated).day())"
            }
            return "Full season releases \(nextEpisode.airDate, format: .dateTime.month(.abbreviated).day().year())"
        }

        if isSeasonPremiere,
           let batch = premiereBatchCount(schedule, premiere: nextEpisode) {
            return firstEpisodesLine(batch, date: nextEpisode.airDate, now: now, calendar: calendar)
        }

        if !isSeasonPremiere, isWeeklyRun(schedule, from: nextEpisode, calendar: calendar) {
            return "New episode every \(nextEpisode.airDate, format: .dateTime.weekday(.wide))"
        }

        if let cadence,
           cadence.isSingleWeekday,
           let weekday = cadence.weekdays.first,
           !isSeasonPremiere, !isWithinAWeek(nextEpisode.airDate, from: now, calendar: calendar) {
            guard let representative = representativeDate(
                forWeekday: weekday,
                after: now,
                calendar: calendar
            ) else { return nil }
            return "New episodes on \(representative, format: .dateTime.weekday(.wide))"
        }

        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: now),
            to: calendar.startOfDay(for: nextEpisode.airDate)
        ).day ?? 0
        if isSeasonPremiere {
            switch days {
            case 0: return "New season today"
            case 1: return "New season tomorrow"
            case 2...6:
                return "New season \(nextEpisode.airDate, format: .dateTime.weekday(.wide))"
            default:
                let sameYear =
                    calendar.component(.year, from: nextEpisode.airDate)
                    == calendar.component(.year, from: now)
                if sameYear {
                    return "New season \(nextEpisode.airDate, format: .dateTime.month(.abbreviated).day())"
                }
                return "New season \(nextEpisode.airDate, format: .dateTime.month(.abbreviated).day().year())"
            }
        } else {
            switch days {
            case 0: return "New episode today"
            case 1: return "New episode tomorrow"
            case 2...6:
                return "New episode \(nextEpisode.airDate, format: .dateTime.weekday(.wide))"
            default:
                let sameYear =
                    calendar.component(.year, from: nextEpisode.airDate)
                    == calendar.component(.year, from: now)
                if sameYear {
                    return "New episode \(nextEpisode.airDate, format: .dateTime.month(.abbreviated).day())"
                }
                return "New episode \(nextEpisode.airDate, format: .dateTime.month(.abbreviated).day().year())"
            }
        }
    }

    private static func firstEpisodesLine(
        _ count: Int, date: Date, now: Date, calendar: Calendar
    ) -> LocalizedStringResource {
        let day = Date.FormatStyle.dateTime.month(.abbreviated).day()
        let format = calendar.isDate(date, equalTo: now, toGranularity: .year) ? day : day.year()
        return "First \(count) episodes \(date, format: format)"
    }

    public static func releaseLine(
        for release: UpcomingRelease, now: Date = Date(), calendar: Calendar = .current
    ) -> LocalizedStringResource {
        let day = Date.FormatStyle.dateTime.month(.abbreviated).day()
        let format = calendar.isDate(release.date, equalTo: now, toGranularity: .year) ? day : day.year()
        let line: LocalizedStringResource
        if release.kind == .digital {
            line = "Digital release \(release.date, format: format)"
        } else if release.episodes.count > 1 {
            let count = release.episodes.count
            line = release.isOpeningBatch
                ? firstEpisodesLine(count, date: release.date, now: now, calendar: calendar)
                : "\(count) episodes \(release.date, format: format)"
        } else if let episode = release.episodes.first,
                  (episode.seasonNumber == 1 && episode.episodeNumber == 1) || episode.absoluteEpisodeNumber == 1 {
            line = "Series premiere \(release.date, format: format)"
        } else {
            line = heroLine(nextEpisode: release.episodes.first, cadence: nil, now: now, calendar: calendar)
                ?? "New episode \(release.date, format: format)"
        }
        guard release.datePrecision == .dateAndTime else { return line }
        return releaseDetail(line, date: release.date, format: .dateTime.hour().minute())
    }

    package static func compactReleaseLine(
        for release: UpcomingRelease, now: Date = .now, calendar: Calendar = .current
    ) -> (short: LocalizedStringResource, dateFormat: Date.FormatStyle) {
        let day = Date.FormatStyle.dateTime.month(.abbreviated).day()
        let format = calendar.isDate(release.date, equalTo: now, toGranularity: .year) ? day : day.year()
        let dateFormat = release.datePrecision == .dateAndTime ? format.hour().minute() : format
        let context: LocalizedStringResource
        if release.kind == .digital {
            context = "Digital"
        } else if release.episodes.count > 1 {
            context = "\(release.episodes.count) episodes"
        } else if release.episodes.first?.episodeNumber == 1, let season = release.episodes.first?.seasonNumber, season > 1 {
            context = "Season \(season)"
        } else {
            context = release.posterSubtitle ?? "New episode"
        }
        return (releaseDetail(context, date: release.date, format: dateFormat), dateFormat)
    }

    package static func releaseDetail(
        _ context: LocalizedStringResource, date: Date, format: Date.FormatStyle
    ) -> LocalizedStringResource {
        LocalizedStringResource(
            "upcoming.release.detail", defaultValue: "\(context) · \(date, format: format)",
            comment: "Compact release information. First placeholder is an already localized release or episode description; second is the localized date or time. Keep both; their order and separator may be adapted."
        )
    }

    private static func representativeDate(
        forWeekday weekday: Int,
        after date: Date,
        calendar: Calendar
    ) -> Date? {
        calendar.nextDate(
            after: date,
            matching: DateComponents(weekday: weekday),
            matchingPolicy: .nextTime
        )
    }

    static func isWeeklyRun(
        _ schedule: [UpcomingEpisode],
        from next: UpcomingEpisode,
        calendar: Calendar
    ) -> Bool {
        let upcoming = schedule
            .filter { $0.airDate >= next.airDate }
            .sorted { $0.airDate < $1.airDate }
        guard upcoming.count >= 3 else { return false }
        for (earlier, later) in zip(upcoming, upcoming.dropFirst()) {
            let days = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: earlier.airDate),
                to: calendar.startOfDay(for: later.airDate)
            ).day
            guard days == 7 else { return false }
        }
        return true
    }

    package static func premiereBatchCount(
        _ schedule: [UpcomingEpisode],
        premiere: UpcomingEpisode,
        calendar: Calendar = .current
    ) -> Int? {
        let season = schedule.filter { $0.seasonNumber == premiere.seasonNumber }
        let premiereDay = calendar.startOfDay(for: premiere.airDate)
        let sameDay = season.filter {
            calendar.startOfDay(for: $0.airDate) == premiereDay
        }
        guard sameDay.count > 1, sameDay.count < season.count else { return nil }
        return sameDay.count
    }

    static func isFullSeasonDrop(_ schedule: [UpcomingEpisode], premiere: UpcomingEpisode) -> Bool {
        let season = schedule.filter { $0.seasonNumber == premiere.seasonNumber }
        guard season.count > 1 else { return false }
        let premiereDay = Calendar.current.startOfDay(for: premiere.airDate)
        return season.allSatisfy {
            Calendar.current.startOfDay(for: $0.airDate) == premiereDay
        }
    }

    static func relativeDay(_ date: Date, from now: Date, calendar: Calendar) -> String? {
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: now),
            to: calendar.startOfDay(for: date)
        ).day ?? 0
        switch days {
        case ..<0: return nil
        case 0: return "today"
        case 1: return "tomorrow"
        case 2...6:
            let weekday = calendar.component(.weekday, from: date)
            guard let symbols = weekdayNameFormatter.weekdaySymbols, symbols.count == 7 else { return nil }
            return symbols[weekday - 1]
        default: return nil
        }
    }

    private static func isWithinAWeek(_ date: Date, from now: Date, calendar: Calendar) -> Bool {
        relativeDay(date, from: now, calendar: calendar) != nil
    }

    private static let weekdayNameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        return f
    }()

    static func formattedDate(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return date.formatted(
            sameYear
                ? .dateTime.month(.abbreviated).day()
                : .dateTime.month(.abbreviated).day().year()
        )
    }

    public static func cardCaption(
        for item: MediaItem,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String? {
        guard let date = item.scheduledAirDate else { return nil }
        if let relative = relativeDay(date, from: now, calendar: calendar) {
            return relative.capitalized
        }
        return formattedDate(date, now: now, calendar: calendar)
    }
}
