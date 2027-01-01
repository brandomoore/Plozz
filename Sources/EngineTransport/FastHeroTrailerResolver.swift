import CoreModels
import Foundation
import MediaTransportCore
import SharedRendering

@MainActor
public enum FastHeroTrailerResolver {
    public static func resolve(
        item: MediaItem,
        identitySources: [MediaSourceRef],
        providerForAccountID: @escaping @MainActor (String) -> (any MediaProvider)?,
        authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving,
        networkFileResolver: (any MediaTransportNetworkFileResolving)? = nil
    ) async -> HeroTrailerSource? {
        var sources = identitySources
        if let accountID = item.sourceAccountID,
           !sources.contains(where: {
               $0.accountID == accountID && $0.itemID == item.id
           }) {
            sources.insert(
                MediaSourceRef(
                    accountID: accountID,
                    itemID: item.id,
                    kind: item.kind
                ),
                at: 0
            )
        }

        return await resolve(item: item, sources: sources[...], providerForAccountID: providerForAccountID,
                             authenticatedHTTPResolver: authenticatedHTTPResolver, networkFileResolver: networkFileResolver)
    }

    private static func resolve(
        item: MediaItem,
        sources: ArraySlice<MediaSourceRef>,
        providerForAccountID: @escaping @MainActor (String) -> (any MediaProvider)?,
        authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving,
        networkFileResolver: (any MediaTransportNetworkFileResolving)?
    ) async -> HeroTrailerSource? {
        func trace(_ stage: @autoclosure () -> String, error: Error? = nil) {
            guard HandoffDiagnostics.isEnabled else { return }
            let reason = error.map {
                ($0 as? AppError).map(HandoffDiagnostics.errorCode) ?? String(($0 as NSError).code)
            }
            HandoffDiagnostics.emit("trailer LOOKUP item=\(HandoffDiagnostics.correlationID(item.id)) stage=\(stage())"
                + (reason.map { " error=\($0)" } ?? ""))
        }

        trace("start sources=\(sources.count)")
        for index in sources.indices {
            let source = sources[index]
            guard !Task.isCancelled else { return nil }
            guard let provider = providerForAccountID(source.accountID) else {
                trace("inactive")
                continue
            }
            let trailers: [MediaItem]
            do {
                trailers = try await provider.trailers(for: source.itemID)
            } catch {
                trace("discovery", error: error)
                continue
            }
            guard !Task.isCancelled, providerForAccountID(source.accountID) != nil else { return nil }
            guard let local = trailers.first(where: { !$0.isYouTubeTrailer }) else {
                trace(trailers.isEmpty ? "empty" : "online-only")
                continue
            }
            trace("local clip=\(HandoffDiagnostics.correlationID(local.id))")

            let request: PlaybackRequest
            let streaming = provider as? any StreamingQualityProviding
            do {
                if provider.kind.playbackInfoIsIdempotent {
                    request = try await provider.playbackInfo(for: local.id)
                } else if let streaming {
                    var options = StreamingPlaybackOptions(quality: .original)
                    options.subtitlesOff = true
                    request = try await streaming.playbackInfo(
                        for: local.id, mediaSourceID: nil, forceTranscode: false, streaming: options
                    )
                } else {
                    trace("unsupported")
                    continue
                }
            } catch {
                trace("negotiation", error: error)
                continue
            }
            let session: HeroTrailerSession?
            if request.streamingSessionID != nil, let streaming {
                session = HeroTrailerSession { await streaming.releaseStreamingSession(request) }
            } else {
                session = nil
            }

            guard !Task.isCancelled, providerForAccountID(source.accountID) != nil else {
                await session?.release()
                return nil
            }
            let duration = local.runtime ?? request.item.runtime ?? 0
            func withFallback(_ candidate: HeroTrailerSource) -> HeroTrailerSource {
                let remaining = sources[(index + 1)...]
                guard !remaining.isEmpty else { return candidate }
                var result = candidate
                result.fallback = {
                    await resolve(item: item, sources: remaining, providerForAccountID: providerForAccountID,
                                  authenticatedHTTPResolver: authenticatedHTTPResolver, networkFileResolver: networkFileResolver)
                }
                return result
            }
            if case .networkFile(let file) = request.playbackSource {
                guard provider.kind == .mediaShare, file.accountID == source.accountID,
                      let resolver = networkFileResolver?.withoutPlaybackAdmission() else {
                    trace("missing-share")
                    await session?.release()
                    continue
                }
                return withFallback(HeroTrailerSource(ownerItemID: item.id, trailerItemID: local.id,
                                                      duration: duration, session: session) {
                    AmbientVideoPlayer(source: .share(file, resolver))
                })
            }
            let url: URL?
            if let streamURL = request.streamURL {
                url = streamURL
            } else if case .some(.authenticatedHTTP(let locator)) =
                request.playbackSource {
                do {
                    url = try await authenticatedHTTPResolver.resolve(locator)
                } catch {
                    trace("authentication", error: error)
                    await session?.release()
                    continue
                }
            } else {
                url = request.playbackSource?.publicURL
            }

            guard let url else {
                trace("missing-url")
                await session?.release()
                continue
            }
            guard !Task.isCancelled, providerForAccountID(source.accountID) != nil else {
                await session?.release()
                continue
            }
            trace("resolved")
            return withFallback(HeroTrailerSource(ownerItemID: item.id, trailerItemID: local.id, url: url,
                                                  duration: duration, session: session))
        }
        return nil
    }
}
