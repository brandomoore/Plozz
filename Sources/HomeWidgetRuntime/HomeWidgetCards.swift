import CoreModels
import Foundation
import MetadataKit
import SharedRendering

public enum HomeWidgetCards {
    public typealias Cards = (watching: [HomeWidgetCard], upcoming: [HomeWidgetCard])

    public struct Context: Sendable {
        public var linkOwners: [String: String]
        public var visibility: HomeLibraryVisibility
        public var spoilers: SpoilerSettings
        public var artwork: ArtworkSettings
        public var metadata: MetadataEnrichmentConfig
        public var locale: Locale
        public var allowsArtworkFetch: Bool

        public init(linkOwners: [String: String] = [:], visibility: HomeLibraryVisibility = .default,
                    spoilers: SpoilerSettings = .default, artwork: ArtworkSettings = .default,
                    metadata: MetadataEnrichmentConfig = .init(), locale: Locale = .current,
                    allowsArtworkFetch: Bool = true) {
            self.linkOwners = linkOwners
            self.visibility = visibility
            self.spoilers = spoilers
            self.artwork = artwork
            self.metadata = metadata
            self.locale = locale
            self.allowsArtworkFetch = allowsArtworkFetch
        }
    }

    public typealias Thumbnail = @Sendable ([ArtworkReference], Bool) async -> (reference: ArtworkReference, data: Data)?
    public typealias Wordmark = @Sendable (MediaItem, ArtworkReference) async -> Data?

    public static func upcomingID(_ release: UpcomingRelease) -> String {
        "upcoming-" + MediaDeepLink.fingerprint(release.id)
    }

    public static func make(
        watching: [MediaItem], upcoming: [UpcomingRelease], context: Context,
        thumbnail: @escaping Thumbnail, wordmark: @escaping Wordmark
    ) async -> Cards {
        let limit = HomeWidgetStore.cardLimit
        async let watchingCards = cards(for: watching.prefix(limit).map { ($0, nil) }, context: context,
                                        thumbnail: thumbnail, wordmark: wordmark)
        async let upcomingCards = cards(for: upcoming.prefix(limit).map { ($0.item, $0) }, context: context,
                                        thumbnail: thumbnail, wordmark: wordmark)
        let mapped = await (watchingCards, upcomingCards)
        return Task.isCancelled ? ([], []) : mapped
    }

    private static func cards(
        for rows: [(MediaItem, UpcomingRelease?)], context: Context, thumbnail: Thumbnail, wordmark: Wordmark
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
            let image = await thumbnail(refs, fetch)
            var logo: Data?
            if let image, !context.artwork.usesPlainTextTitles,
               !context.spoilers.shouldHideText(for: item), !context.spoilers.shouldHideThumbnail(for: item) {
                logo = await wordmark(item, image.reference)
            }
            guard !Task.isCancelled else { return [] }
            result.append(HomeWidgetCard(
                id: id, title: title, subtitle: subtitle == title ? nil : subtitle,
                progress: release == nil ? item.resumeProgressFraction : nil,
                remainingTime: remaining,
                releaseDate: release?.date, hasReleaseTime: release?.datePrecision == .dateAndTime,
                artwork: image?.data, wordmark: logo,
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
        // Providers can put a stream URL or file path in the display name when a title is
        // missing.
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
        // The widget cannot safely blur episode frames, so neither spoiler protection mode
        // may export the frame bytes.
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
}
