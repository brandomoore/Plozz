#if os(iOS)
import CoreModels
import CoreNetworking
import CoreUI
import Foundation
import MediaDownloads
import MetadataKit
import UIKit

enum PlozziOSDownloadArtwork {
    @MainActor
    static func policy(settings: ArtworkSettings, appLanguage: AppLanguageSettingsModel) -> ArtworkPresentationPolicy {
        ArtworkPresentationPolicy(
            area: .downloads, settings: settings, providers: MetadataProviderSettingsStore().load(),
            logoLanguage: (appLanguage.locale ?? .current).identifier
        )
    }

    enum Failure: Error {
        case unavailable
        case invalidImage
    }

    static func references(
        for item: MediaItem, policy: ArtworkPresentationPolicy = .init(area: .downloads),
        role: PinnedMediaSnapshot.ArtworkRole = .landscape
    ) -> [ArtworkReference] {
        let policy = policy.forArea(.downloads)
        let subject = role == .landscape ? item : ArtworkRouter.seriesArtworkItem(for: item)
        var seen = Set<ArtworkReference>()
        return placements(for: subject, role: role).flatMap { policy.references(for: subject, placement: $0) }
            .filter { seen.insert($0).inserted }
    }

    static func placements(
        for item: MediaItem, role: PinnedMediaSnapshot.ArtworkRole = .landscape
    ) -> [ArtworkPlacement] {
        role.placements(for: item)
    }

    static func lookup(
        for item: MediaItem, router: ArtworkRouter = .shared,
        role: PinnedMediaSnapshot.ArtworkRole = .landscape, language: String = Locale.current.identifier
    ) async -> URL? {
        await ArtworkSession.artworkResolveLimiter.run {
            guard !Task.isCancelled else { return nil }
            return await router.artworkURL(for: item, placements: placements(for: item, role: role), language: language)
        }
    }

    static func load(
        for item: MediaItem, policy: ArtworkPresentationPolicy = .init(area: .downloads),
        router: ArtworkRouter = .shared,
        role: PinnedMediaSnapshot.ArtworkRole = .landscape,
        resolveSeries: (@Sendable (_ accountID: String, _ seriesID: String) async throws -> MediaItem?)? = nil
    ) async throws -> Data {
        let placement: ArtworkPlacement? = switch role {
        case .poster: .poster
        case .logo: .logo
        case .landscape: policy.placement
        }
        let policy = policy.forArea(.downloads).forPlacement(placement)
        try Task.checkCancellation()
        if role == .logo {
            var subject = item
            // Some libraries advertise a custom wordmark only on the show's own record.
            if item.kind == .episode || item.kind == .season,
               references(for: item, policy: policy, role: .logo).isEmpty,
               let account = item.sourceAccountID, let id = item.seriesID,
               let parent = try await resolveSeries?(account, id),
               parent.kind == .series, parent.id == id, parent.sourceAccountID == account {
                subject = parent
            }
            try Task.checkCancellation()
            let logoItem = subject
            guard let image = await HeroLogoPreloader.imageForDownload(
                references: references(for: logoItem, policy: policy, role: .logo),
                fallback: { await lookup(for: logoItem, router: router, role: .logo, language: policy.artworkLanguage) },
                prefersOnlineArtwork: policy.prefersOnlineArtwork
            ) else { throw Failure.unavailable }
            let png = await Task.detached(priority: .utility) { image.pngData() }.value
            try Task.checkCancellation()
            guard let png, !png.isEmpty, png.count <= 15_000_000 else { throw Failure.invalidImage }
            return png
        }
        guard let artwork = await ArtworkFirstPaintResolver.resolve(
            references: references(for: item, policy: policy, role: role),
            variant: role == .poster ? .posterCard : .landscapeCard,
            maxAspectRatio: role == .poster ? 1 : nil,
            asyncOnlineURL: { await lookup(for: item, router: router, role: role, language: policy.artworkLanguage) },
            prefersOnlineArtwork: policy.prefersOnlineArtwork,
            background: true
        ) else { throw Failure.unavailable }
        let data = await Task.detached(priority: .utility) {
            artwork.image.jpegData(compressionQuality: 0.85)
        }.value
        try Task.checkCancellation()
        guard let data, !data.isEmpty, data.count <= 15_000_000 else { throw Failure.invalidImage }
        return data
    }
}
#endif
