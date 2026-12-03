#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public extension EnvironmentValues {
    @Entry var plozzLinkSourceIDs: [String: String] = [:]
}

enum DetailPlozzLink {
    /// Picker IDs can be qualified with a different backing item and account.
    /// Only a deliberate file choice contributes a provider media-source ID.
    static func url(for item: MediaItem, sourceIDs: [String: String], explicitVersion: MediaVersion? = nil) -> URL? {
        guard [.movie, .series, .video, .episode].contains(item.kind),
              item.locallyValidatedPlayableSource,
              let account = explicitVersion?.sourceAccountID ?? item.sourceAccountID,
              let sourceID = sourceIDs[account] else { return nil }
        let versionID: String?
        if let explicitVersion {
            guard account == item.sourceAccountID || explicitVersion.sourceItemID != nil else { return nil }
            versionID = explicitVersion.playbackMediaSourceID
        } else {
            versionID = item.explicitVersionSelection ? item.selectedVersionID : nil
        }
        return MediaDeepLink.itemURL(
            accountID: sourceID, itemID: explicitVersion?.sourceItemID ?? item.id,
            versionID: versionID
        )
    }
}
#endif
