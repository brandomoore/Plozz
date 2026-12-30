import Foundation
import CoreModels

struct HeroForegroundModel: Equatable {
    let itemID: String
    let title: String   // l10n:content — server media title, or a caller-resolved spoiler mask (see above); UILabel can't hold Text
    let logoURL: URL?
    let metadataText: String?
    let ratingBadgeText: String?
    let scheduleLine: String?
    let overview: String?
    let ratings: [ExternalRating]
    let familyGuidanceAge: Double?
    let pills: [Pill]
    let selectedIndex: Int
    let heroFocused: Bool
    let dots: Dots?

    struct Pill: Equatable {
        enum Kind: Equatable { case play, request, downloadStatus, moreInfo, watchlist, next }
        let kind: Kind
        let text: String?
        let systemImage: String?
        /// Progress is a fraction from 0 to 1, not a percentage.
        let progress: Double?
        var prominent: Bool = false
        /// When localizedTitle is present, text holds only the episode suffix.
        var localizedTitle: LocalizedStringResource? = nil
    }

    struct Dots: Equatable {
        let count: Int
        let index: Int
        var autoAdvance: Bool = false
        var dwellStart: Date? = nil
        var dwellDuration: Double = 0
        var pausedAt: Date? = nil
    }
}

enum HeroForegroundModelBuilder {
    struct PillInput: Equatable {
        let kind: HeroForegroundModel.Pill.Kind
        var isFavorite: Bool = false
        var resumeProgress: Double? = nil
        var isResume: Bool = false
        var isStarting: Bool = false
        var resumeRemainingText: String? = nil
        var seasonEpisodeText: String? = nil
        var downloadProgress: Double? = nil
        var prominent: Bool = false
        var requestTitle: LocalizedStringResource? = nil
        var requestSystemImage: String? = nil
    }

    static func metadataText(for item: MediaItem) -> String? {
        var parts: [String] = []
        if let productionYear = item.productionYear {
            parts.append(String(productionYear))
        }
        parts.append(
            contentsOf: GenreDisplayFormatter.displayNames(
                for: Array(item.genres.prefix(3))
            )
        )
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }

    /// A missing rating on a list item does not mean NR; the provider may supply a
    /// certification only in the detail record.
    static func ratingBadgeText(for item: MediaItem) -> String? {
        item.ratingBadge?.label
    }

    static func seasonEpisodeButtonText(for item: MediaItem) -> String? {
        guard item.kind == .episode,
              let season = item.seasonNumber,
              let episode = item.episodeNumber else { return nil }
        return "S\(season) E\(episode)"
    }

    static func titleText(for item: MediaItem, maskedTitle: String?) -> String {
        if item.kind == .episode,
           let parentTitle = item.parentTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !parentTitle.isEmpty {
            return parentTitle
        }
        if let maskedTitle { return maskedTitle }
        return item.title
    }

    static func pill(for input: PillInput) -> HeroForegroundModel.Pill {
        switch input.kind {
        case .play:
            if let p = input.resumeProgress, p > 0, p < 1, let remaining = input.resumeRemainingText {
                let trailing = input.seasonEpisodeText.map { "\($0) • \(remaining)" } ?? remaining
                return HeroForegroundModel.Pill(
                    kind: .play, text: trailing, systemImage: "play.fill", progress: p
                )
            }
            let startsWatching = input.isStarting && !input.isResume
            if startsWatching {
                return HeroForegroundModel.Pill(
                    kind: .play,
                    text: input.seasonEpisodeText.map { " · " + $0 },
                    systemImage: "play.fill",
                    progress: nil,
                    localizedTitle: LocalizedStringResource(
                        "Start watching",
                        comment: "Play an unstarted first episode. The season and episode numbers follow this label."
                    )
                )
            }
            let title: LocalizedStringResource = input.isResume ? "Resume" : "Play"
            return HeroForegroundModel.Pill(
                kind: .play,
                text: input.seasonEpisodeText.map { " " + $0 },
                systemImage: "play.fill",
                progress: nil,
                localizedTitle: title
            )
        case .request:
            return HeroForegroundModel.Pill(
                kind: .request,
                text: input.requestTitle == nil ? "Request" : nil,
                systemImage: input.requestSystemImage ?? "plus.circle",
                progress: nil,
                prominent: input.prominent,
                localizedTitle: input.requestTitle
            )
        case .downloadStatus:
            if let progress = input.downloadProgress {
                let pct = Int((progress * 100).rounded())
                return HeroForegroundModel.Pill(
                    kind: .downloadStatus,
                    text: "\(pct)%",
                    systemImage: "arrow.down.circle",
                    progress: progress,
                    prominent: input.prominent
                )
            }
            return HeroForegroundModel.Pill(
                kind: .downloadStatus,
                text: input.requestTitle == nil ? "Requested" : nil,
                systemImage: input.requestSystemImage ?? "clock",
                progress: nil, prominent: input.prominent,
                localizedTitle: input.requestTitle
            )
        case .moreInfo:
            return HeroForegroundModel.Pill(
                kind: .moreInfo,
                text: input.prominent ? "More Info" : nil,
                systemImage: "info.circle",
                progress: nil,
                prominent: input.prominent
            )
        case .watchlist:
            return HeroForegroundModel.Pill(
                kind: .watchlist,
                text: nil,
                systemImage: input.isFavorite ? "bookmark.fill" : "bookmark",
                progress: nil
            )
        case .next:
            return HeroForegroundModel.Pill(
                kind: .next, text: nil, systemImage: "chevron.forward", progress: nil
            )
        }
    }

    static func model(
        item: MediaItem,
        overviewVisible: Bool,
        ratingsVisible: Bool = true,
        showsContentRatings: Bool = true,
        ratingPreferences: DetailPageSettings = .default,
        maskedTitle: String?,
        pillInputs: [PillInput],
        selectedIndex: Int,
        heroFocused: Bool,
        slideCount: Int,
        slideIndex: Int,
        scheduleLine: String? = nil,
        dotsAutoAdvance: Bool = false,
        dotsDwellStart: Date? = nil,
        dotsDwellDuration: Double = 0,
        dotsPausedAt: Date? = nil
    ) -> HeroForegroundModel {
        let presentation = HeroPresentation(item: item, artworkStyle: .landscape, surface: .home)
        let pills = pillInputs.map(pill(for:))
        let clamped = pills.isEmpty ? 0 : min(max(selectedIndex, 0), pills.count - 1)
        let dots: HeroForegroundModel.Dots? =
            slideCount > 1
            ? HeroForegroundModel.Dots(
                count: slideCount,
                index: slideIndex,
                autoAdvance: dotsAutoAdvance,
                dwellStart: dotsDwellStart,
                dwellDuration: dotsDwellDuration,
                pausedAt: dotsPausedAt
            )
            : nil
        return HeroForegroundModel(
            itemID: item.id,
            title: titleText(for: item, maskedTitle: maskedTitle),
            logoURL: item.logoURL,
            metadataText: metadataText(for: item),
            ratingBadgeText: showsContentRatings ? ratingBadgeText(for: item) : nil,
            scheduleLine: scheduleLine,
            overview: overviewVisible
                ? HeroContentPolicy.homeDescription(for: presentation)?.overviewPlainText
                : nil,
            ratings: ratingPreferences.headerRatings(
                from: item.ratings, kind: presentation.kind, isAnime: presentation.isAnime, hidesRatings: !ratingsVisible
            ),
            familyGuidanceAge: ratingPreferences.headerFamilyGuidanceAge(
                from: presentation.familyGuidanceAge, hidesRatings: !ratingsVisible
            ),
            pills: pills,
            selectedIndex: clamped,
            heroFocused: heroFocused,
            dots: dots
        )
    }
}
