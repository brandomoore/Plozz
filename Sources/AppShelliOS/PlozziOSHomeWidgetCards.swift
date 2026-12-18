#if os(iOS)
import CoreModels
import CoreUI
import Foundation
import MetadataKit
import UIKit

enum PlozziOSHomeWidgetCards {
    typealias Cards = (watching: [HomeWidgetCard], upcoming: [HomeWidgetCard])

    struct Context: Sendable {
        var linkOwners: [String: String] = [:]
        var visibility: HomeLibraryVisibility = .default
        var spoilers: SpoilerSettings = .default
        var artwork: ArtworkSettings = .default
        var metadata: MetadataEnrichmentConfig = .init()
        var locale: Locale = .current
        var allowsArtworkFetch = true
    }

    private static let metadataBaseline = MetadataEnrichmentConfig.resolved()

    static func upcomingID(_ release: UpcomingRelease) -> String {
        "upcoming-" + MediaDeepLink.fingerprint(release.id)
    }

    @MainActor
    static func make(
        watching: [MediaItem], upcoming: [UpcomingRelease], appModel: PlozziOSAppModel, allowsArtworkFetch: Bool = true
    ) async -> Cards {
        let active = appModel.accountsProviders.activeAccountIDs
        let owners = appModel.accounts.filter { active.contains($0.id) }.map { ($0.id, $0.mediaLinkSourceID) }
        let context = Context(
            linkOwners: Dictionary(owners, uniquingKeysWith: { first, _ in first }),
            visibility: appModel.settings.homeVisibility.visibility, spoilers: appModel.settings.spoilers.settings,
            artwork: appModel.settings.cardStyle.artwork,
            metadata: metadataBaseline.merged(withUserOverrides: appModel.metadataProviderSettingsModel.settings),
            locale: appModel.appLanguage.locale ?? .current, allowsArtworkFetch: allowsArtworkFetch
        )
        return await make(watching: watching, upcoming: upcoming, context: context)
    }

    static func make(
        watching: [MediaItem], upcoming: [UpcomingRelease], context: Context, cache: ArtworkImageCache = .shared
    ) async -> Cards {
        let limit = HomeWidgetStore.cardLimit
        async let watchingCards = cards(for: watching.prefix(limit).map { ($0, nil) }, context: context, cache: cache)
        async let upcomingCards = cards(for: upcoming.prefix(limit).map { ($0.item, $0) }, context: context, cache: cache)
        let mapped = await (watchingCards, upcomingCards)
        return Task.isCancelled ? ([], []) : mapped
    }

    private static func cards(
        for rows: [(MediaItem, UpcomingRelease?)], context: Context, cache: ArtworkImageCache
    ) async -> [HomeWidgetCard] {
        var result: [HomeWidgetCard] = [], seen = Set<String>()
        for (item, release) in rows {
            guard !Task.isCancelled else { return [] }
            let id = release.map(upcomingID)
                ?? "watching-" + MediaDeepLink.fingerprint(item.stablePresentationID)
            guard seen.insert(id).inserted else { continue }
            let title: String? // l10n:content - media title or already localized spoiler label.
            if item.kind == .episode, let series = displayText(item.parentTitle) {
                title = series
            } else if context.spoilers.shouldHideText(for: item) {
                title = localized(context.spoilers.maskedTitle(for: item), context.locale)
            } else {
                title = displayText(item.title)
            }
            guard let title else { continue }
            let remaining = release == nil ? item.resumeRemainingText : nil
            let subtitle: String? // l10n:content - media metadata or already localized release cue.
            if let release { subtitle = localized(release.cardCue, context.locale) }
            else if item.kind == .episode {
                subtitle = displayText(item.seasonEpisodeLabel ?? item.episodeCaptionDetail(spoilers: context.spoilers))
            } else { subtitle = remaining == nil ? displayText(item.subtitle) : nil }
            let refs = references(for: item, watching: release == nil, lead: result.isEmpty, context: context)
            let fetch = context.allowsArtworkFetch && result.count < HomeWidgetStore.maximumVisibleCards
            let image = await thumbnail(refs, allowsFetch: fetch, cache: cache)
            var wordmark: Data?
            if let image, !context.spoilers.shouldHideText(for: item), !context.spoilers.shouldHideThumbnail(for: item),
               let logo = await HeroLogoPreloader.cachedCardWordmark(for: item, over: image.reference) {
                wordmark = encodedImage(logo, preservingAlpha: true)
            }
            guard !Task.isCancelled else { return [] }
            result.append(HomeWidgetCard(
                id: id, title: title, subtitle: subtitle == title ? nil : subtitle,
                progress: release == nil ? item.resumeProgressFraction : nil,
                remainingTime: remaining,
                releaseDate: release?.date, hasReleaseTime: release?.datePrecision == .dateAndTime,
                artwork: image?.data, wordmark: wordmark,
                destination: release == nil ? watchingDestination(for: item, context: context) : nil
            ))
        }
        return result
    }

    private static func localized(_ value: LocalizedStringResource, _ locale: Locale) -> String {
        var value = value
        value.locale = locale
        return String(localized: value) // l10n:content — widget snapshot stores resolved presentation text.
    }

    private static func displayText(_ raw: String?) -> String? {
        guard let raw, raw.utf8.count <= 4_096 else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // A provider can return a stream locator in place of a missing display name.
        guard !text.isEmpty, !text.contains("://"), !text.hasPrefix("/"), !text.contains("\\"),
              !text.lowercased().hasPrefix("file:"), text.rangeOfCharacter(from: .controlCharacters) == nil,
              text.range(of: #"(?:^|[?&\s])[\w.-]+="#, options: .regularExpression) == nil else { return nil }
        return String(text.prefix(160))
    }

    private static func watchingDestination(for item: MediaItem, context: Context) -> URL? {
        guard item.locallyValidatedPlayableSource, let accountID = item.sourceAccountID,
              let owner = context.linkOwners[accountID],
              let url = MediaDeepLink.itemURL(accountID: owner, itemID: item.id, versionID: item.selectedVersionID),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if context.visibility.continueWatchingAction == .play { parts.query = "play" }
        guard let link = parts.url, MediaDeepLink.parse(link) != nil else { return nil }
        return link
    }

    private static func references(for item: MediaItem, watching: Bool, lead: Bool, context: Context) -> [ArtworkReference] {
        // The widget cannot blur an episode frame safely: never export its bytes in either protection mode.
        let protected = context.spoilers.shouldHideThumbnail(for: item)
        let seriesOnly = protected || (item.kind == .episode && watching && context.visibility.continueWatchingUsesSeriesArtwork)
        let area: ArtworkArea = watching ? .continueWatching : .homeRows
        let subject = seriesOnly ? ArtworkRouter.seriesArtworkItem(for: item) : item
        let placements: [ArtworkPlacement]
        if !watching {
            placements = [.homeHero, .poster]
        } else if item.kind == .episode && !seriesOnly {
            placements = [.episodeThumbnail]
        } else if lead {
            placements = [.homeHero, .landscapeCard, .detailBackdrop, .poster]
        } else {
            placements = [.landscapeCard, .detailBackdrop, .poster]
        }
        let library = seriesOnly ? item.seriesArtworkReferences() :
            placements.flatMap { context.artwork.artworkReferences(for: item, placement: $0, in: area) }
        let online: [ArtworkReference] = subject.supportsExternalArtworkLookup ? placements.flatMap { placement in
            let candidates = subject.metadataArtworkURLs(for: placement)
            guard !candidates.isEmpty else { return [ArtworkReference]() }
            let field: MetadataField = placement == .episodeThumbnail ? .episodeThumbnail :
                placement == .poster ? .posterURL : .backdropURL
            return context.metadata.orderedSources(for: field, query: MetadataQuery(subject)).compactMap { source in
                candidates.first { $0.source == source }.map { ArtworkReference.remote($0.value) }
            }
        } : []
        let prefersOnline = context.artwork.prefersOnlineArtwork(in: area, placement: placements.first)
        let candidates = (prefersOnline ? online + library : library + online)
            + (placements == [.episodeThumbnail] ? item.seriesArtworkReferences() : [])
        let allowed = protected ? item.excludingEpisodeStills(from: candidates) : candidates
        var seen = Set<ArtworkReference>()
        return Array(allowed.filter { seen.insert($0).inserted }.prefix(6))
    }

    private static func thumbnail(
        _ refs: [ArtworkReference], allowsFetch: Bool, cache: ArtworkImageCache
    ) async -> (reference: ArtworkReference, data: Data)? {
        func result(_ image: UIImage, _ reference: ArtworkReference) -> (ArtworkReference, Data)? {
            encodedImage(image).map { (reference, $0) }
        }
        for ref in refs {
            for variant in [ArtworkImageVariant.posterPreview, .posterCard, .landscapeCard, .heroPreview] {
                if let image = cache.cachedImage(for: ref, variant: variant), let hit = result(image, ref) { return hit }
            }
        }
        guard allowsFetch else { return nil }
        // One request at a time per shelf; try alternate artwork without probing every source on a slow server.
        var attempted = Set<ArtworkReference>()
        for ref in refs {
            guard !Task.isCancelled, attempted.count < 3 else { return nil }
            let request: ArtworkReference
            if case let .remote(url) = ref {
                guard ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { continue }
                request = .remote(ArtworkImageVariant.posterPreview.requestURL(for: url))
            } else { request = ref }
            guard attempted.insert(request).inserted else { continue }
            if let image = await fetchThumbnail(request, cache: cache), let hit = result(image, ref) { return hit }
        }
        return nil
    }

    private static func fetchThumbnail(_ reference: ArtworkReference, cache: ArtworkImageCache) async -> UIImage? {
        switch reference {
        case .networkFile:
            return await cache.image(for: reference, variant: .posterPreview, background: true)
        case let .remote(url):
            let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 3)
            guard let (bytes, response) = try? await ArtworkSession.shared.bytes(for: request) else { return nil }
            defer { bytes.task.cancel() }
            let limit = 512 * 1_024
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  response.expectedContentLength <= limit else { return nil }
            var data = Data()
            do {
                for try await byte in bytes {
                    guard data.count < limit, !Task.isCancelled else { return nil }
                    data.append(byte)
                }
            } catch { return nil }
            guard !Task.isCancelled else { return nil }
            return ArtworkImageCache.downsample(data, maxPixelSize: 320)
        }
    }

    private static func encodedImage(_ image: UIImage, preservingAlpha: Bool = false) -> Data? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            let size = image.size, longest = max(size.width, size.height)
            guard longest.isFinite, size.width > 0, size.height > 0 else { return nil }
            let scale = min(1, (preservingAlpha ? 240 : 320) / longest)
            let rect = CGRect(x: 0, y: 0, width: max(1, floor(size.width * scale)), height: max(1, floor(size.height * scale)))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = !preservingAlpha
            format.preferredRange = .standard
            let renderer = UIGraphicsImageRenderer(size: rect.size, format: format)
            let data = preservingAlpha ? renderer.pngData { _ in image.draw(in: rect) }
                : renderer.jpegData(withCompressionQuality: 0.72) { _ in image.draw(in: rect) }
            return !data.isEmpty && data.count <= (preservingAlpha ? 32 : 64) * 1_024 ? data : nil
        }
    }
}
#endif
