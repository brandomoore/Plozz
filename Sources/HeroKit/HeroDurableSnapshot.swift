import CoreModels
import Foundation

public enum HeroDurableSnapshot {
    public static func isDurable(_ item: MediaItem) -> Bool {
        guard !claimsPosition(item) else { return false }
        return !item.sources.contains { source in
            var probe = item
            probe.resumePosition = source.resumePosition
            probe.playedPercentage = source.playedPercentage
            probe.unwatchedEpisodeCount = source.unwatchedEpisodeCount
            probe.isPlayed = source.isPlayed
            return claimsPosition(probe)
        }
    }

    /// Jellyfin can report only a percentage for a partially watched series, while a missing
    /// runtime can hide a real resume position from the fraction.
    private static func claimsPosition(_ item: MediaItem) -> Bool {
        item.resumeProgressFraction != nil || (item.resumePosition ?? 0) > 0
    }

    public static func filter(_ items: [MediaItem]) -> [MediaItem] {
        items.filter(isDurable)
    }
}
