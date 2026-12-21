#if canImport(SwiftUI) && canImport(AVFoundation)
import CoreModels
import CoreNetworking
import FeaturePlayback
import MetadataKit
@_exported import PlaybackSelectionKit
import SwiftUI

public extension CinemaPreviewSession {
    /// Only the initial presentation calls this, never an episode handoff,
    /// version change, source failover or player recovery.
    func playIfNeeded(
        before item: MediaItem, startPosition: TimeInterval,
        accounts: [ResolvedAccount], profileID: String, isKids: Bool, disabledLibraryKeys: Set<String>,
        settings: PlaybackSettings, offlineResolver: (any OfflinePlaybackResolving)?,
        behavior: SubtitleBehavior, style: SubtitleStyle, subtitlePolicy: SubtitlePolicy, audioPolicy: AudioPolicy,
        preferences: PlaybackPreferencesStore, factory: EngineFactory,
        resolver: any AuthenticatedHTTPResourceResolving,
        streamingOptions: (any MediaProvider) -> StreamingPlaybackOptions?,
        isCurrent: @escaping @MainActor () -> Bool, actions: @escaping Actions
    ) async throws {
        guard !OfflineMode.shared.isEnabled,
              let feature = CinemaPreviewQueue.feature(before: item, startPosition: startPosition, settings: settings,
                                                       primaryAccountID: accounts.first?.account.id) else { return }
        let local = await offlineResolver?.localPlaybackURL(for: item, versionID: item.selectedVersionID)
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        guard local == nil else { return }
        let discovery = CinemaPreviewDiscovery(
            settings: settings.cinemaPreviews, accounts: accounts, profileID: profileID,
            isKids: isKids, disabledLibraryKeys: disabledLibraryKeys, metadata: .household, isCurrent: isCurrent
        )
        try await run(
            feature: feature,
            discover: { try await discovery.previews(for: feature, startPosition: startPosition) },
            isCurrent: { !OfflineMode.shared.isEnabled && isCurrent() },
            makePlayer: { clip, position in
                guard let source = clip.sourceAccountID,
                      let provider = accounts.first(where: { $0.account.id == source })?.provider,
                      !clip.isYouTubeTrailer, !clip.opensExternalSource else { throw AppError.accessRestricted }
                let model = PlayerViewModel(
                    provider: provider, itemID: clip.id, mediaSourceID: clip.selectedVersionID,
                    offlineItem: clip, behavior: behavior, style: style,
                    subtitlePolicy: subtitlePolicy, audioPolicy: audioPolicy,
                    playbackSettings: settings, streamingOptions: streamingOptions(provider),
                    startPosition: position, engineFactory: factory,
                    authenticatedHTTPResolver: resolver, preferencesStore: preferences,
                    cinemaSession: self
                )
                #if os(tvOS)
                model.enableOnDemandDisplayTransitions()
                #endif
                return model
            },
            markWatched: { discovery.markWatched($0) },
            actions: actions
        )
    }
}
#endif
