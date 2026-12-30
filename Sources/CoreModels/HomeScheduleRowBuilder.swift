import Foundation

public struct SeriesScheduleContext: Sendable {
    public let series: MediaItem
    public let upcoming: UpcomingEpisode?
    public let presence: EpisodePresenceIndex
    public let seerStatus: MediaAvailabilityStatus?

    public init(
        series: MediaItem,
        upcoming: UpcomingEpisode?,
        presence: EpisodePresenceIndex,
        seerStatus: MediaAvailabilityStatus? = nil
    ) {
        self.series = series
        self.upcoming = upcoming
        self.presence = presence
        self.seerStatus = seerStatus
    }
}

public struct SeriesScheduleEntry: Sendable, Equatable {
    public let series: MediaItem
    public let state: EpisodeReleaseState

    public init(series: MediaItem, state: EpisodeReleaseState) {
        self.series = series
        self.state = state
    }
}

public enum HomeScheduleRowBuilder {
    public static func rows(
        from contexts: [SeriesScheduleContext],
        now: Date = Date(),
        grace: EpisodeGraceConfig = .default
    ) -> (airingSoon: [SeriesScheduleEntry], recentlyAiredMissing: [SeriesScheduleEntry]) {
        var airingSoon: [(entry: SeriesScheduleEntry, airDate: Date)] = []
        var missing: [(entry: SeriesScheduleEntry, airDate: Date)] = []

        for context in contexts {
            guard let state = EpisodeReleaseStateMachine.state(
                upcoming: context.upcoming,
                presence: context.presence,
                seerStatus: context.seerStatus,
                now: now,
                grace: grace
            ) else { continue }

            let entry = SeriesScheduleEntry(series: context.series, state: state)
            switch state {
            case .upcoming(let e):
                airingSoon.append((entry, e.airDate))
            case .airedMissing(let e):
                missing.append((entry, e.airDate))
            case .airedGracePeriod, .requested, .present:
                continue
            }
        }

        airingSoon.sort { $0.airDate < $1.airDate }   // soonest first
        missing.sort { $0.airDate > $1.airDate }      // most recently aired first
        return (airingSoon.map(\.entry), missing.map(\.entry))
    }
}
