#if os(iOS) || os(macOS)
import CoreModels
import CoreNetworking
import Foundation
import MediaDownloads
import MediaTransportCore
import ProviderPlex

package enum ProviderDownloadError: LocalizedError {
    case unavailable(String)
    case nativeServer(LocalizedStringResource)

    package var errorDescription: String? {
        switch self {
        case .unavailable(let message): message
        case .nativeServer(let message): String(localized: message) // l10n:content — LocalizedError requires resolved text.
        }
    }
}

package enum ManagedDownloadResolution {
    package static func originalLocator(
        for source: ManagedHTTPDownloadSource, playback: PlaybackRequest
    ) throws -> AuthenticatedHTTPPlaybackLocator {
        guard case .authenticatedHTTP(let locator) = playback.downloadableOriginalSource,
              locator.deliveryMode == .directFile, locator.provider == source.provider,
              locator.accountID == source.accountID, locator.itemID == source.itemID,
              source.mediaSourceID == nil || locator.mediaSourceID == source.mediaSourceID else {
            throw MediaDownloadError.unsupportedSource
        }
        return locator
    }

    package static func prepare(
        source: ManagedHTTPDownloadSource, provider: any MediaProvider,
        resolve: @escaping @Sendable (AuthenticatedHTTPPlaybackLocator) async throws -> URL,
        updateSource: @escaping ManagedDownloadEngine.SourceUpdater,
        updatePreparationProgress: @escaping ManagedDownloadEngine.PreparationProgressUpdater
    ) async throws -> ManagedDownloadEngine.Resolution {
        let playback = try await provider.playbackInfo(
            for: source.itemID,
            mediaSourceID: source.mediaSourceID,
            forceTranscode: source.quality != .original
        )
        if case .constrained(let constraint) = source.quality {
            let streamURL: URL
            if case .authenticatedHTTP(let locator) =
                playback.playbackSource {
                streamURL = try await resolve(
                    locator
                )
            } else if let legacyURL = playback.streamURL {
                streamURL = legacyURL
            } else {
                throw MediaTransportError.unsupportedCapability(
                    "This server did not provide an offline rendition."
                )
            }
            guard
                  var components = URLComponents(
                    url: streamURL,
                    resolvingAgainstBaseURL: false
                  ) else {
                throw MediaTransportError.unsupportedCapability(
                    "This server did not provide an offline rendition."
                )
            }
            var items = components.queryItems ?? []
            func setQueryItem(_ name: String, _ value: String) {
                items.removeAll {
                    $0.name.caseInsensitiveCompare(name) == .orderedSame
                }
                items.append(URLQueryItem(name: name, value: value))
            }
            switch source.provider {
            case .plex:
                let audioStreamID = playback.audioTracks.first {
                    track in
                    source.preferredAudioLanguages.contains {
                        preferred in
                        LanguageMatch.matches(
                            preferred,
                            track.language
                        )
                    }
                }?.id
                    ?? playback.audioTracks.first {
                        $0.isDefault
                    }?.id
                    ?? playback.audioTracks.first?.id
                let textSubtitleStreamID = playback.subtitleTracks
                    .first {
                        $0.isDefault && !$0.isImageBasedSubtitle
                    }?.id
                    ?? playback.subtitleTracks.first {
                        !$0.isImageBasedSubtitle
                    }?.id
                guard let constrainedURL =
                        PlexOfflineTranscodeURLBuilder.makeURL(
                            from: streamURL,
                            maximumVideoBitrateBps:
                                constraint.maximumVideoBitrateBps,
                            maximumHeight: constraint.maximumHeight,
                            audioStreamID: audioStreamID,
                            textSubtitleStreamID:
                                textSubtitleStreamID,
                            includesTextSubtitle:
                                source.includesTextSubtitleTracks,
                            includesAllAudioTracks:
                                source.includesAllAudioTracks
                        ) else {
                    throw MediaTransportError.unsupportedCapability(
                        "This Plex server did not provide a compatible offline rendition."
                    )
                }
                return try await PlexOfflineDownloadQueue.prepare(
                    progressiveURL: constrainedURL,
                    source: source,
                    expectedDuration: playback.item.runtime,
                    expectedAudioLanguages: source.includesAllAudioTracks
                        ? playback.audioTracks.map(\.language) : nil,
                    updateSource: updateSource,
                    updatePreparationProgress:
                        updatePreparationProgress
                )
            case .jellyfin, .emby:
                if let audioStreamID = playback.audioTracks.first(
                    where: { track in
                        source.preferredAudioLanguages.contains {
                            LanguageMatch.matches(
                                $0,
                                track.language
                            )
                        }
                    }
                )?.id {
                    setQueryItem(
                        "AudioStreamIndex",
                        String(audioStreamID)
                    )
                }
                setQueryItem(
                    "VideoBitrate",
                    String(constraint.maximumVideoBitrateBps)
                )
                setQueryItem(
                    "MaxHeight",
                    String(constraint.maximumHeight)
                )
            default:
                throw MediaTransportError.unsupportedCapability(
                    "This server cannot create reduced-quality downloads."
                )
            }

            components.queryItems = items
            guard let constrainedURL = components.url else {
                throw MediaTransportError.unsupportedCapability(
                    "The offline rendition URL was invalid."
                )
            }
            return .init(
                url: constrainedURL,
                expectedDuration: playback.item.runtime,
                cleanupURL: nil
            )
        }
        let locator = try originalLocator(for: source, playback: playback)
        return .init(
            url: try await resolve(locator),
            expectedDuration: playback.item.runtime,
            cleanupURL: nil
        )
    }
}

private enum PlexOfflineDownloadQueue {
    static func prepare(
        progressiveURL: URL,
        source: ManagedHTTPDownloadSource,
        expectedDuration: TimeInterval?,
        expectedAudioLanguages: [String?]?,
        updateSource: @escaping ManagedDownloadEngine.SourceUpdater,
        updatePreparationProgress:
            @escaping ManagedDownloadEngine.PreparationProgressUpdater
    ) async throws -> ManagedDownloadEngine.Resolution {
        guard let rootURL =
                PlexOfflineTranscodeURLBuilder.makeDownloadQueueURL(
                    from: progressiveURL
                ) else {
            throw PlexOfflineDownloadQueueError.invalidRequest
        }

        let reference: ManagedHTTPPreparationReference
        if let existing = source.preparationReference {
            reference = existing
        } else {
            let queueResponse = try await send(
                QueueResponse.self,
                to: rootURL,
                method: "POST"
            )
            guard let queueID =
                    queueResponse.MediaContainer.DownloadQueue.first?.id else {
                throw PlexOfflineDownloadQueueError.invalidResponse
            }
            let addURL = try makeAddURL(
                rootURL: rootURL,
                progressiveURL: progressiveURL,
                queueID: queueID,
                source: source
            )
            let addResponse = try await send(
                AddResponse.self,
                to: addURL,
                method: "POST"
            )
            guard let itemID =
                    addResponse.MediaContainer.AddedQueueItems.first?.id
                    ?? addResponse.MediaContainer.DownloadQueueItem.first?.id
            else {
                throw PlexOfflineDownloadQueueError.invalidResponse
            }
            reference = ManagedHTTPPreparationReference(
                queueIdentifier: String(queueID),
                itemIdentifier: String(itemID)
            )
            try await updateSource(
                ManagedHTTPDownloadSource(
                    provider: source.provider,
                    accountID: source.accountID,
                    itemID: source.itemID,
                    mediaSourceID: source.mediaSourceID,
                    quality: source.quality,
                    includesAllAudioTracks:
                        source.includesAllAudioTracks,
                    includesTextSubtitleTracks:
                        source.includesTextSubtitleTracks,
                    preferredAudioLanguages:
                        source.preferredAudioLanguages,
                    preparationReference: reference
                )
            )
        }

        while true {
            try Task.checkCancellation()
            let itemsURL = try endpoint(
                rootURL: rootURL,
                path: [
                    reference.queueIdentifier,
                    "items"
                ]
            )
            let response = try await send(
                ItemsResponse.self,
                to: itemsURL,
                method: "GET"
            )
            guard let item = response.MediaContainer.DownloadQueueItem.first(
                where: {
                    String($0.id) == reference.itemIdentifier
                }
            ) else {
                await discard(
                    rootURL: rootURL,
                    reference: reference,
                    source: source,
                    updateSource: updateSource
                )
                throw PlexOfflineDownloadQueueError.missingItem
            }
            if item.TranscodeSession?.error == true {
                await discard(
                    rootURL: rootURL,
                    reference: reference,
                    source: source,
                    updateSource: updateSource
                )
                throw PlexOfflineDownloadQueueError.serverFailure
            }
            await updatePreparationProgress(
                item.TranscodeSession?.progress.map {
                    min(1, max(0, $0 / 100))
                }
            )
            switch item.status.lowercased() {
            case "available":
                await updatePreparationProgress(1)
                let mediaURL = try endpoint(
                    rootURL: rootURL,
                    path: [
                        reference.queueIdentifier,
                        "item",
                        reference.itemIdentifier,
                        "media"
                    ]
                )
                let cleanupURL = try endpoint(
                    rootURL: rootURL,
                    path: [
                        reference.queueIdentifier,
                        "items",
                        reference.itemIdentifier
                    ]
                )
                return .init(
                    url: mediaURL,
                    expectedDuration: expectedDuration,
                    cleanupURL: cleanupURL,
                    expectedAudioLanguages: expectedAudioLanguages
                )
            case "failed", "error", "cancelled", "expired":
                await discard(
                    rootURL: rootURL,
                    reference: reference,
                    source: source,
                    updateSource: updateSource
                )
                throw PlexOfflineDownloadQueueError.serverFailure
            case "waiting", "pending", "processing", "transcoding",
                 "preparing", "queued":
                try await Task.sleep(nanoseconds: 2_000_000_000)
            default:
                throw PlexOfflineDownloadQueueError.invalidStatus(
                    item.status
                )
            }
        }
    }

    private static func makeAddURL(
        rootURL: URL,
        progressiveURL: URL,
        queueID: Int,
        source: ManagedHTTPDownloadSource
    ) throws -> URL {
        let progressiveItems = URLComponents(
            url: progressiveURL,
            resolvingAgainstBaseURL: false
        )?.queryItems ?? []
        func value(_ name: String) -> String? {
            progressiveItems.first {
                $0.name.caseInsensitiveCompare(name) == .orderedSame
            }?.value
        }
        let metadataPath =
            value("path") ?? "/library/metadata/\(source.itemID)"
        let sessionID = UUID().uuidString.lowercased()
        var queryItems = [
            URLQueryItem(name: "keys", value: metadataPath),
            URLQueryItem(name: "path", value: metadataPath),
            URLQueryItem(name: "directPlay", value: "0"),
            URLQueryItem(name: "directStream", value: "0"),
            URLQueryItem(name: "directStreamAudio", value: "1"),
            URLQueryItem(name: "protocol", value: "http"),
            URLQueryItem(name: "fastSeek", value: "1"),
            URLQueryItem(name: "session", value: sessionID),
            URLQueryItem(
                name: "mediaIndex",
                value: value("mediaIndex") ?? "0"
            ),
            URLQueryItem(
                name: "partIndex",
                value: value("partIndex") ?? "0"
            ),
            URLQueryItem(name: "mediaBufferSize", value: "50000"),
            URLQueryItem(name: "hasMDE", value: "1"),
            URLQueryItem(name: "subtitleSize", value: "0"),
            URLQueryItem(name: "videoQuality", value: "100"),
            URLQueryItem(
                name: "videoResolution",
                value: value("videoResolution")
            ),
            URLQueryItem(
                name: "maxVideoBitrate",
                value: value("maxVideoBitrate")
            ),
            URLQueryItem(name: "audioBoost", value: "0"),
            URLQueryItem(name: "autoAdjustSubtitle", value: "0"),
            URLQueryItem(
                name: "advancedSubtitles",
                value: source.includesTextSubtitleTracks ? "text" : "none"
            ),
            URLQueryItem(name: "copyts", value: "1"),
            URLQueryItem(
                name: "X-Plex-Client-Profile-Name",
                value: "Generic"
            ),
            URLQueryItem(
                name: "X-Plex-Client-Profile-Extra",
                value: PlexOfflineTranscodeURLBuilder.downloadQueueProfile(
                    includesAllAudioTracks: source.includesAllAudioTracks
                )
            )
        ]
        if !source.includesAllAudioTracks, let audioStreamID = value("audioStreamID") {
            queryItems.append(
                URLQueryItem(name: "audioStreamID", value: audioStreamID)
            )
        }
        if source.includesTextSubtitleTracks,
           let subtitleStreamID = value("subtitleStreamID") {
            queryItems.append(
                URLQueryItem(
                    name: "subtitleStreamID",
                    value: subtitleStreamID
                )
            )
            queryItems.append(
                URLQueryItem(name: "subtitles", value: "auto")
            )
        } else {
            queryItems.append(
                URLQueryItem(name: "subtitles", value: "none")
            )
        }
        return try endpoint(
            rootURL: rootURL,
            path: [String(queueID), "add"],
            queryItems: queryItems
        )
    }

    private static func discard(
        rootURL: URL,
        reference: ManagedHTTPPreparationReference,
        source: ManagedHTTPDownloadSource,
        updateSource: @escaping ManagedDownloadEngine.SourceUpdater
    ) async {
        if let url = try? endpoint(
            rootURL: rootURL,
            path: [
                reference.queueIdentifier,
                "items",
                reference.itemIdentifier
            ]
        ) {
            var request = URLRequest(
                url: url,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 20
            )
            request.httpMethod = "DELETE"
            _ = try? await OfflineNetworkSession.shared.data(for: request)
        }
        do {
            try await updateSource(
                ManagedHTTPDownloadSource(
                    provider: source.provider,
                    accountID: source.accountID,
                    itemID: source.itemID,
                    mediaSourceID: source.mediaSourceID,
                    quality: source.quality,
                    includesAllAudioTracks: source.includesAllAudioTracks,
                    includesTextSubtitleTracks:
                        source.includesTextSubtitleTracks,
                    preferredAudioLanguages:
                        source.preferredAudioLanguages
                )
            )
        } catch {
            PlozzLog.networking.error("Unable to persist cleared offline preparation")
        }
    }

    private static func endpoint(
        rootURL: URL,
        path: [String],
        queryItems: [URLQueryItem] = []
    ) throws -> URL {
        guard var components = URLComponents(
            url: rootURL,
            resolvingAgainstBaseURL: false
        ) else {
            throw PlexOfflineDownloadQueueError.invalidRequest
        }
        components.path += "/" + path.joined(separator: "/")
        components.queryItems = (components.queryItems ?? []) + queryItems
        guard let url = components.url else {
            throw PlexOfflineDownloadQueueError.invalidRequest
        }
        return url
    }

    private static func send<Response: Decodable>(
        _ type: Response.Type,
        to url: URL,
        method: String
    ) async throws -> Response {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 30
        )
        request.httpMethod = method
        request.setValue(
            "application/json",
            forHTTPHeaderField: "Accept"
        )
        request.setValue(
            "1.0.0",
            forHTTPHeaderField: "X-Plex-Pms-Api-Version"
        )
        let (data, response) = try await OfflineNetworkSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw PlexOfflineDownloadQueueError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw PlexOfflineDownloadQueueError.rejected(
                status: httpResponse.statusCode
            )
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw PlexOfflineDownloadQueueError.invalidResponse
        }
    }

    private struct QueueResponse: Decodable {
        struct Container: Decodable {
            struct Queue: Decodable {
                let id: Int
            }
            let DownloadQueue: [Queue]
        }
        let MediaContainer: Container
    }

    private struct AddResponse: Decodable {
        struct Container: Decodable {
            struct Item: Decodable {
                let id: Int
            }
            let AddedQueueItems: [Item]
            let DownloadQueueItem: [Item]

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(
                    keyedBy: CodingKeys.self
                )
                AddedQueueItems = try container.decodeIfPresent(
                    [Item].self,
                    forKey: .AddedQueueItems
                ) ?? []
                DownloadQueueItem = try container.decodeIfPresent(
                    [Item].self,
                    forKey: .DownloadQueueItem
                ) ?? []
            }

            private enum CodingKeys: String, CodingKey {
                case AddedQueueItems
                case DownloadQueueItem
            }
        }
        let MediaContainer: Container
    }

    private struct ItemsResponse: Decodable {
        struct Container: Decodable {
            struct Item: Decodable {
                struct Session: Decodable {
                    let progress: Double?
                    let error: Bool?
                }
                let id: Int
                let status: String
                let TranscodeSession: Session?
            }
            let DownloadQueueItem: [Item]
        }
        let MediaContainer: Container
    }
}

private enum PlexOfflineDownloadQueueError: LocalizedError {
    case invalidRequest
    case invalidResponse
    case rejected(status: Int)
    case missingItem
    case serverFailure
    case invalidStatus(String)

    var errorDescription: String? { // l10n:content — LocalizedError protocol requires resolved text
        let resource: LocalizedStringResource
        switch self {
        case .invalidRequest:
            resource = "Plex could not build the offline download request."
        case .invalidResponse:
            resource = "Plex returned an invalid offline download response."
        case let .rejected(status):
            resource = "Plex rejected offline download preparation with HTTP \(status)."
        case .missingItem:
            resource = "Plex removed the prepared download before it could be transferred."
        case .serverFailure:
            resource = "Plex could not prepare this offline rendition."
        case let .invalidStatus(status):
            resource = "Plex returned an unknown offline download status: \(status)."
        }
        return String(localized: resource) // l10n:content — LocalizedError requires resolved text.
    }
}
#endif
