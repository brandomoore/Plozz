import CoreModels
import CoreNetworking
import Foundation

/// Retry only definitive file failures, before an engine or playback reporter owns the request.
@MainActor
public enum AutomaticPlaybackRecovery {
    private struct Failure: Hashable {
        let profile, account, server, user, item, source: String
        let bytes: Int64?
    }

    private static var failures: [Failure: ContinuousClock.Instant] = [:]

    public static func resolve(
        item: MediaItem?, sourceID: String?, mode: PlaybackVersionSelectionMode?,
        provider: any MediaProvider, profileID: String?, capabilities: MediaCapabilities,
        isCurrent: @MainActor () -> Bool, negotiate: @MainActor (String?) async throws -> PlaybackRequest
    ) async throws -> PlaybackRequest {
        guard mode == .automatic || mode == .serverOrder, let item, !item.explicitVersionSelection,
              !item.isExtra, !item.isTrailer, item.kind == .episode || item.kind == .movie,
              provider.kind == .jellyfin || provider.kind == .emby,
              let sourceID, sourceID == item.selectedVersionID,
              let first = item.versions.first(where: { $0.playbackMediaSourceID == sourceID && !$0.isExternalSource }),
              first.sourceAccountID == nil || first.sourceAccountID == item.sourceAccountID,
              first.sourceItemID == nil || first.sourceItemID == item.id
        else { return try await negotiate(sourceID) }

        let session = provider.session
        func key(_ version: MediaVersion) -> Failure? {
            guard let profileID, let account = item.sourceAccountID, let id = version.playbackMediaSourceID else { return nil }
            return Failure(profile: profileID, account: account, server: session.server.id, user: session.userID,
                           item: item.id, source: id, bytes: version.sizeBytes)
        }
        func coolingDown(_ version: MediaVersion) -> Bool {
            guard let key = key(version), let until = failures[key] else { return false }
            return until > .now
        }
        var alternatives: [MediaVersion]?
        var tried = Set<String>()
        func next() -> MediaVersion? {
            if alternatives == nil {
                let owned = item.versions.filter {
                    !$0.isExternalSource && ($0.sourceAccountID == nil || $0.sourceAccountID == item.sourceAccountID)
                        && ($0.sourceItemID == nil || $0.sourceItemID == item.id)
                }
                alternatives = mode == .serverOrder ? owned
                    : DetailPlaybackSelection.episodeCandidates(for: item, in: owned, recovering: true)
            }
            func available(_ version: MediaVersion) -> Bool {
                guard let id = version.playbackMediaSourceID, !id.isEmpty else { return false }
                return !tried.contains(id) && !coolingDown(version)
            }
            if mode == .serverOrder { return alternatives?.first(where: available) }
            let remaining = (alternatives ?? []).filter(available)
            return DetailPlaybackSelection.reliableCandidates(remaining)
                .recommendedSelection(for: capabilities, preferProviderOrderOnTie: true)
        }

        var candidate = first
        if coolingDown(first), let alternative = next() {
            candidate = alternative
        }
        for attempt in 1...3 {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            guard let id = candidate.playbackMediaSourceID else { throw StreamingQualityError.sourceUnavailable }
            tried.insert(id)
            do {
                var request = try await negotiate(id)
                let stale = Task.isCancelled || !isCurrent()
                let placeholder = isPlaceholder(request, advertised: candidate)
                if stale || placeholder {
                    if let sessionID = request.streamingSessionID ?? request.playSessionID,
                       let owner = provider as? any VideoPlaybackSessionReleasing {
                        try await owner.releaseVideoPlaybackSession(itemID: item.id, sessionID: sessionID)
                    } else if let owner = provider as? any StreamingQualityProviding {
                        await owner.releaseStreamingSession(request)
                    }
                    if stale { throw CancellationError() }
                    throw StreamingQualityError.sourceUnavailable
                }
                if let key = key(candidate) { failures.removeValue(forKey: key) }
                request.item.selectedVersionID = id
                return request
            } catch StreamingQualityError.sourceUnavailable {
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
                if let key = key(candidate) {
                    if failures.count >= 128, let oldest = failures.min(by: { $0.value < $1.value }) {
                        failures.removeValue(forKey: oldest.key)
                    }
                    failures[key] = .now.advanced(by: .seconds(120))
                }
                guard attempt < 3, let alternative = next() else { throw StreamingQualityError.sourceUnavailable }
                PlozzLog.playback.info("Playback rejected an unavailable file; trying the next eligible version.")
                candidate = alternative
            }
        }
        throw StreamingQualityError.sourceUnavailable
    }

    static func isPlaceholder(_ request: PlaybackRequest, advertised: MediaVersion) -> Bool {
        guard !request.isTranscoding, request.deliveryMode == .directPlay,
              let expected = advertised.duration, expected >= 600,
              let size = advertised.sizeBytes, size >= 10_000_000,
              let actual = request.sourceMetadata?.fileSizeBytes, actual > 0, actual < 256_000,
              actual < size / 100 else { return false }
        let duration = request.item.runtime ?? 0
        return (duration > 0 && duration < expected / 4)
            || (request.audioTracks.isEmpty && request.sourceMetadata?.audio == nil)
    }
}
