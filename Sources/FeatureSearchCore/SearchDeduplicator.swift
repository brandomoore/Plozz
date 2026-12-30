import Foundation
import CoreModels

public enum SearchDeduplicator {
    public static func deduplicate(
        _ items: [MediaItem],
        identitySources: (MediaItem) -> [MediaSourceRef] = { _ in [] },
        serverInfo: (String) -> SourceServerInfo? = { _ in nil }
    ) -> [MediaItem] {
        MediaItemMerger.merge(items, serverInfo: serverInfo, identitySources: identitySources)
    }
}
