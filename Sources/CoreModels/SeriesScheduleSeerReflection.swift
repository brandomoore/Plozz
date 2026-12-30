import Foundation

public enum SeriesScheduleSeerReflection {
    public static func seerStatus(
        for upcoming: UpcomingEpisode,
        availability: MediaRequestAvailability?
    ) -> MediaAvailabilityStatus? {
        guard let availability else { return nil }
        if let season = upcoming.seasonNumber,
           let match = availability.seasons.first(where: { $0.number == season }) {
            return match.status
        }
        return availability.status
    }

    public static func requestableMissingSeason(
        for upcoming: UpcomingEpisode,
        availability: MediaRequestAvailability?
    ) -> Int? {
        guard let availability, let season = upcoming.seasonNumber,
              let match = availability.seasons.first(where: { $0.number == season }) else {
            return nil
        }
        return match.isRequestable ? season : nil
    }
}
