import CoreModels
import Foundation

public enum HeroPlayTargetResolver {
    public static func linkedPlaybackTarget(
        for item: MediaItem, provider: any MediaProvider, scope: LibraryMatchScope
    ) async throws -> MediaItem {
        if item.kind == .season, item.seriesID != nil {
            let next = try await HeroEpisodeResolver.resolve(for: item, provider: provider) { rows, parent in
                rows.compactMap { scope.linkedChild($0, of: parent) }
            }
            guard let next else { throw AppError.notFound }
            return next
        }
        guard let target = await playbackTarget(for: item, provider: provider),
              target.locallyValidatedPlayableSource, scope.allowsPlaybackTarget(target, for: item)
        else { throw AppError.notFound }
        return target
    }

    public static func playbackTarget(
        for item: MediaItem,
        provider: any MediaProvider
    ) async -> MediaItem? {
        guard var target = await resolve(item: item, provider: provider) else {
            return nil
        }
        if target.sourceAccountID == nil, let accountID = item.sourceAccountID {
            target = target.taggingSource(accountID)
        }
        return target
    }

    public static func resolve(
        item: MediaItem,
        provider: any MediaProvider
    ) async -> MediaItem? {
        switch item.kind {
        case .movie, .episode, .video:
            return item
        case .series, .season:
            return try? await HeroEpisodeResolver.resolve(for: item, provider: provider)
        default:
            return nil
        }
    }
}
