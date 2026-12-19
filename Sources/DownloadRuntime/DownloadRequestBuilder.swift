#if os(iOS) || os(macOS)
import CoreModels
import Foundation
import MediaDownloads
import ProviderSilo

package enum DownloadRequestBuilder {
    @MainActor
    package static func make(
        item: MediaItem, provider: any MediaProvider, kind: ProviderKind?,
        identity: MediaIdentity, snapshot: PinnedMediaSnapshot,
        versionID: String?, mediaSourceID: String?, label: String? = nil,
        groupID: String?, batchID: String?, batchKind: DownloadBatchKind?,
        batchTitle: String?, batchExpectedCount: Int?,
        quality: DownloadQuality, policy: DownloadNetworkPolicy, languages: [String],
        release: (PlaybackRequest) async -> Void = { _ in },
        checkQuality: () async throws -> Void
    ) async throws -> DownloadRequest {
        guard let kind, kind == provider.kind, let accountID = item.sourceAccountID, !accountID.isEmpty,
              !item.opensExternalSource, item.locallyValidatedPlayableSource, !item.isMetadataOnlyEpisode,
              item.kind == .episode || item.kind == .movie else { throw AppError.accessRestricted }
        if let silo = provider as? SiloProvider {
            guard accountID == silo.accountID else { throw AppError.accessRestricted }
            let preset = try SiloOfflineDownload.preset(quality)
            let capability = try await silo.downloadCapability()
            guard capability.quality_presets.contains(preset.name) else {
                throw ProviderDownloadError.nativeServer("This Silo account cannot prepare the selected download quality.")
            }
            let detail = try await silo.item(id: item.id)
            let selected = mediaSourceID.flatMap { id in detail.versions.first { $0.id == id } }
                ?? detail.versions.first
            guard detail.id == item.id, detail.kind == item.kind, let selected,
                  mediaSourceID == nil || selected.id == mediaSourceID else {
                throw AppError.notFound
            }
            return DownloadRequest.managedHTTP(
                identity: identity,
                source: ManagedHTTPDownloadSource(
                    provider: .silo, accountID: silo.accountID, itemID: item.id, mediaSourceID: selected.id,
                    quality: quality,
                    includesAllAudioTracks: quality != .original,
                    preferredAudioLanguages: languages),
                snapshot: PinnedMediaSnapshot(item: detail.taggingSource(item.sourceAccountID ?? silo.accountID), sourceUserID: snapshot.sourceUserID),
                versionID: selected.id, versionLabel: selected.displayLabel,
                groupID: groupID, batchID: batchID, batchKind: batchKind,
                batchTitle: batchTitle, batchExpectedCount: batchExpectedCount,
                expectedBytes: quality == .original ? selected.sizeBytes : nil,
                fileExtension: quality == .original ? selected.container : "mp4", quality: quality)
        }
        let playback = try await provider.playbackInfo(
            for: item.id,
            mediaSourceID: mediaSourceID,
            forceTranscode: false
        )
        await release(playback)
        try Task.checkCancellation()
        // Scope the download to the version being downloaded so a title's 4K and
        // 1080p copies are separate records — and so playback can tell which one
        // is actually on disk instead of playing whichever exists.
        let versionLabel = label ?? item.versions
            .first { $0.id == versionID }?
            .displayLabel
        let request: DownloadRequest

        switch playback.downloadableOriginalSource {
        case .networkFile(let locator):
            guard kind == .mediaShare, locator.accountID == accountID else { throw AppError.accessRestricted }
            guard quality == .original else {
                throw ProviderDownloadError.unavailable(
                    "Network shares support Original quality only."
                )
            }
            request = DownloadRequest.directShare(
                identity: identity,
                locator: locator,
                snapshot: snapshot,
                versionID: versionID,
                versionLabel: versionLabel,
                groupID: groupID,
                batchID: batchID,
                batchKind: batchKind,
                batchTitle: batchTitle,
                batchExpectedCount: batchExpectedCount,
                expectedBytes: locator.representation.size,
                quality: .original
            )
        case .authenticatedHTTP(let locator):
            guard locator.deliveryMode == .directFile,
                  locator.provider == kind, locator.accountID == accountID, locator.itemID == item.id,
                  mediaSourceID == nil || locator.mediaSourceID == mediaSourceID,
                  kind != .mediaShare else {
                throw ProviderDownloadError.unavailable(
                    "This server did not provide a downloadable original file."
                )
            }
            if quality != .original {
                try await checkQuality()
            }
            let source = ManagedHTTPDownloadSource(
                provider: kind,
                accountID: accountID,
                itemID: item.id,
                mediaSourceID: locator.mediaSourceID ?? mediaSourceID,
                quality: quality,
                includesAllAudioTracks: quality != .original
                    && (kind == .plex || (kind == .emby && !playback.audioTracks.isEmpty)),
                preferredAudioLanguages: languages
            )
            if policy.maximumBytesPerSecond != nil, source.requiresUncappedRenditionTransfer {
                throw ProviderDownloadError.unavailable(
                    "This converted download cannot be speed-limited. Choose Original or set Download Speed to Full Speed."
                )
            }
            let fileExtension = playback.sourceFileName.map {
                ($0 as NSString).pathExtension
            }
            request = DownloadRequest.managedHTTP(
                identity: identity,
                source: source,
                snapshot: snapshot,
                versionID: versionID,
                versionLabel: versionLabel,
                groupID: groupID,
                batchID: batchID,
                batchKind: batchKind,
                batchTitle: batchTitle,
                batchExpectedCount: batchExpectedCount,
                expectedBytes: quality == .original
                    ? playback.sourceMetadata?.fileSizeBytes
                    : Self.estimatedRenditionBytes(
                        runtime: item.runtime,
                        quality: quality
                    ),
                fileExtension: quality == .original
                    ? fileExtension
                    : (source.requiresUncappedRenditionTransfer ? "movpkg" : "mp4"),
                quality: quality
            )
        case .publicURL, .networkDisc, .dlnaResource, nil:
            throw ProviderDownloadError.unavailable(
                "This playback source cannot be downloaded for offline use."
            )
        }
        return request
    }

    package static func estimatedRenditionBytes(
        runtime: TimeInterval?,
        quality: DownloadQuality
    ) -> Int64? {
        guard let runtime, runtime > 0,
              case .constrained(let constraint) = quality else {
            return nil
        }
        let audioAndContainerBitsPerSecond = 256_000.0
        let estimatedBits = runtime
            * (Double(constraint.maximumVideoBitrateBps) + audioAndContainerBitsPerSecond)
        return Int64(exactly: (estimatedBits / 8).rounded(.up))
    }
}
#endif
