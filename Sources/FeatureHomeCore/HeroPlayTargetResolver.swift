import CoreModels
import Foundation
import HeroKit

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

    /// What a "Play" tap should actually start for `item`.
    ///
    /// A whole series or season can never be played: the container holds no media, so
    /// Jellyfin answers `PlaybackInfo` with a 500 and Plex reports `notFound` —
    /// both surfacing to the viewer as a generic playback error. Every platform
    /// must therefore resolve it to its next-up/resume EPISODE before
    /// handing it to the player, which is what this does. Returns `nil` when no
    /// episode can be resolved (the caller should open the show instead of
    /// starting playback).
    ///
    /// Unlike ``resolve(item:provider:)`` this also stamps the resolved episode
    /// with the original item's account, so best-source routing and playback
    /// address the server the show actually came from. Prefer this at Play sites.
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
