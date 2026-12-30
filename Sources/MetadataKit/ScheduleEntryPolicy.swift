import Foundation

public enum ScheduleEntryPolicy {

    /// TVmaze and TheTVDB put specials and even films in season zero. A missing season can
    /// still mean a regular episode because AniList numbers episodes absolutely.
    public static func isRegularEpisode(seasonNumber: Int?) -> Bool {
        guard let seasonNumber else { return true }
        return seasonNumber > 0
    }
}
