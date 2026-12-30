import Foundation

/// Providers disagree on season boundaries, so summing earlier season lengths cannot reliably
/// recover an absolute episode number.
public struct EpisodePresenceIndex: Sendable, Equatable {
    public struct SeasonEpisode: Hashable, Sendable {
        public let season: Int
        public let episode: Int
        public init(season: Int, episode: Int) {
            self.season = season
            self.episode = episode
        }
    }

    private var seasonEpisodeItems: [SeasonEpisode: MediaItem]
    private var absoluteItems: [Int: MediaItem]

    public init(ownedEpisodes: [MediaItem]) {
        var seasonEpisode: [SeasonEpisode: MediaItem] = [:]
        var absolute: [Int: MediaItem] = [:]
        for episode in ownedEpisodes where episode.kind == .episode {
            if let s = episode.seasonNumber, let e = episode.episodeNumber {
                let key = SeasonEpisode(season: s, episode: e)
                if seasonEpisode[key] == nil { seasonEpisode[key] = episode }
            }
            if let e = episode.episodeNumber, episode.seasonNumber == nil || episode.seasonNumber == 1 {
                if absolute[e] == nil { absolute[e] = episode }
            }
        }
        self.seasonEpisodeItems = seasonEpisode
        self.absoluteItems = absolute
    }

    public func presentItem(for upcoming: UpcomingEpisode) -> MediaItem? {
        if let absolute = upcoming.absoluteEpisodeNumber {
            return absoluteItems[absolute]
        }
        if let season = upcoming.seasonNumber, let episode = upcoming.episodeNumber {
            return seasonEpisodeItems[SeasonEpisode(season: season, episode: episode)]
        }
        return nil
    }

    public var isEmpty: Bool { seasonEpisodeItems.isEmpty && absoluteItems.isEmpty }
}

public struct EpisodeGraceConfig: Sendable {
    public var exactGrace: TimeInterval
    public var calendar: Calendar

    public init(exactGrace: TimeInterval = 6 * 60 * 60, calendar: Calendar = .current) {
        self.exactGrace = exactGrace
        self.calendar = calendar
    }

    public static let `default` = EpisodeGraceConfig()

    public func missingThreshold(for upcoming: UpcomingEpisode) -> Date {
        missingThreshold(airDate: upcoming.airDate, datePrecision: upcoming.datePrecision)
    }

    public func missingThreshold(airDate: Date, datePrecision: AirDatePrecision) -> Date {
        switch datePrecision {
        case .dateAndTime:
            return airDate.addingTimeInterval(exactGrace)
        case .dateOnly:
            let startOfAirDay = calendar.startOfDay(for: airDate)
            return calendar.date(byAdding: .day, value: 1, to: startOfAirDay) ?? startOfAirDay
        }
    }
}

public enum EpisodeReleaseStateMachine {
    public static func state(
        upcoming: UpcomingEpisode?,
        presence: EpisodePresenceIndex,
        seerStatus: MediaAvailabilityStatus? = nil,
        now: Date = Date(),
        grace: EpisodeGraceConfig = .default
    ) -> EpisodeReleaseState? {
        if let upcoming, let owned = presence.presentItem(for: upcoming) {
            return .present(item: owned)
        }
        guard let upcoming else { return nil }

        if let seerStatus, Self.reflectsRequest(seerStatus) {
            return .requested(upcoming)
        }

        if now < upcoming.airDate {
            return .upcoming(upcoming)
        }
        return now < grace.missingThreshold(for: upcoming)
            ? .airedGracePeriod(upcoming)
            : .airedMissing(upcoming)
    }

    static func reflectsRequest(_ status: MediaAvailabilityStatus) -> Bool {
        switch status {
        case .pending, .processing, .partiallyAvailable:
            return true
        case .unknown, .available, .deleted:
            return false
        }
    }
}
