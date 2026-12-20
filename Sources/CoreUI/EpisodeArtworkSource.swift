import CoreModels
import Foundation
import MetadataKit

/// Shared by the episode card and its warmer so source preference, explicit
/// artwork references, and spoiler protection select the same image.
public struct EpisodeArtworkSource: Sendable {
    public let references: [ArtworkReference]
    public let pinIdentity: String
    public let fallbackURL: @Sendable () async -> URL?
    public let policy: ArtworkPresentationPolicy
    public let treatment: EpisodeColumnPresentation.ArtworkTreatment
    #if canImport(UIKit)
    public let requestIdentity: String
    private let prefersOnlineArtwork: Bool
    #endif

    public init(
        item: MediaItem, spoilerSettings: SpoilerSettings,
        policy: ArtworkPresentationPolicy = .init(area: .episodes),
        router: ArtworkRouter = .shared
    ) {
        self.policy = policy
        treatment = .init(item: item, spoilerSettings: spoilerSettings)
        let seriesOnly = item.isUpcomingUnaired || treatment == .placeholder
        var seen = Set<ArtworkReference>()
        let seriesReferences = seriesOnly ? item.protectedSeriesArtworkReferences() : item.seriesArtworkReferences()
        // Schedule placeholders inherit the show's backdrop. Never resolve an
        // episode still for them, even if online artwork is preferred.
        let primary: [ArtworkReference] = if item.isUpcomingUnaired {
            item.artworkReferences(for: .detailBackdrop)
        } else if seriesOnly {
            []
        } else {
            item.artworkReferences(for: .episodeThumbnail)
        }
        references = (primary + seriesReferences)
            .filter { seen.insert($0).inserted }
        // Posterless episode and spoiler-safe show art otherwise have the same
        // empty reference list. Their prepared images must never share a key.
        pinIdentity = "\(item.stablePresentationID)|\(seriesOnly ? "series-artwork" : "episode-artwork")"
        let placements: [ArtworkPlacement] = seriesOnly
            ? [.detailBackdrop, .seriesPoster] : [.episodeThumbnail, .detailBackdrop, .seriesPoster]
        fallbackURL = {
            let online = await router.artworkURL(for: item, placements: placements, language: policy.artworkLanguage)
            guard !Task.isCancelled else { return nil }
            let local = item.libraryArtworkURL(item.fallbackArtworkURL)
            guard seriesOnly else { return online ?? local }
            let candidates = [online, local].compactMap { $0 }.map(ArtworkReference.remote)
            guard case let .remote(url)? = item.excludingEpisodeStills(from: candidates).first else { return nil }
            return url
        }
        #if canImport(UIKit)
        prefersOnlineArtwork = policy.prefersOnlineArtwork
        requestIdentity = ArtworkResolveKey.make(
            references: references, variant: .landscapeCard, maxAspectRatio: nil,
            pinIdentity: pinIdentity,
            providerPolicyIdentity: policy.identity
        )
        #endif
    }

    #if canImport(UIKit)
    @MainActor
    public var preparedArtwork: FirstPaintArtwork? {
        ArtworkSeedMemo.prepared(for: requestIdentity, variant: .landscapeCard)
    }

    @MainActor
    public func resolve(background: Bool = false) async -> FirstPaintArtwork? {
        if let preparedArtwork { return preparedArtwork }
        guard let artwork = await ArtworkFirstPaintResolver.resolve(
            references: references, variant: .landscapeCard,
            asyncOnlineURL: fallbackURL,
            prefersOnlineArtwork: prefersOnlineArtwork,
            sharedKey: background ? nil : requestIdentity, background: background
        ), !Task.isCancelled else { return nil }
        ArtworkSeedMemo.store(artwork, for: requestIdentity)
        return artwork
    }

    @MainActor
    public func prepare() async {
        _ = await resolve(background: true)
    }
    #endif
}
