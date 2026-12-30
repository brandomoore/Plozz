import CoreModels
import Foundation
import HeroKit

/// Hero curation must not consume stale rows while their live replacements load.
public enum HomeHeroLaunchPolicy {
    /// Only skip a higher-priority feed once it has actually answered empty.
    /// Never race a local title against a preferred discovery or collection source.
    public static func openingSource(
        for settings: HeroSettings, content: HomeContent, pending: Set<HomeRowKind>,
        supportsDiscoveryOpener: Bool = false
    ) -> HeroSourceKind? {
        guard settings.isActive else { return nil }
        for source in settings.sources {
            switch source {
            case .continueWatching:
                guard !pending.contains(.continueWatching) else { return nil }
                if content.continueWatching.isEmpty { continue }
            case .recentlyAdded:
                guard !pending.contains(.recentlyAdded) else { return nil }
                if content.latest.isEmpty { continue }
            case .watchlist:
                guard !pending.contains(.watchlist) else { return nil }
                if content.watchlist.isEmpty { continue }
            case .featured:
                if !settings.allowsDiscovery || settings.discoverySources.isEmpty { continue }
                guard supportsDiscoveryOpener, settings.sources.first == .featured, settings.sources.count > 1,
                      !settings.usesDiscoveryWatchlistSeeds || !pending.contains(.watchlist),
                      !settings.hideWatched || !settings.isEnabled(.continueWatching) || !pending.contains(.continueWatching)
                else { return nil }
                return .featured
            case .collection:
                if settings.collections.isEmpty { continue }
                return nil
            case .randomFromLibrary:
                return nil
            }
            return source
        }
        return nil
    }

    public static func openingSettings(_ settings: HeroSettings, source: HeroSourceKind) -> HeroSettings {
        var opening = settings
        opening.sources = [source]
        opening.maxItems = 1
        return opening
    }

    public static func isAwaitingSources(
        settings: HeroSettings,
        loadingRows: Set<HomeRowKind>,
        isShowingTrackerPreview: Bool = false
    ) -> Bool {
        guard settings.isActive else { return false }
        return settings.sources.contains { source in
            switch source {
            case .continueWatching: isShowingTrackerPreview || loadingRows.contains(.continueWatching)
            case .recentlyAdded: loadingRows.contains(.recentlyAdded)
            case .watchlist: loadingRows.contains(.watchlist)
            case .randomFromLibrary: loadingRows.contains(.libraries)
            case .featured: settings.usesDiscoveryWatchlistSeeds && loadingRows.contains(.watchlist)
            case .collection: false
            }
        }
    }

    public static func content(
        _ content: HomeContent,
        awaitingLiveContinueWatching: Bool,
        loadingRows: Set<HomeRowKind> = []
    ) -> HomeContent {
        var live = content
        if awaitingLiveContinueWatching || loadingRows.contains(.continueWatching) {
            live.continueWatching = []
        }
        if loadingRows.contains(.recentlyAdded) { live.latest = [] }
        if loadingRows.contains(.watchlist) { live.watchlist = [] }
        if loadingRows.contains(.libraries) { live.libraries = [] }
        return live
    }
}

/// Canonical text/facts/credits policy shared by Home and detail heroes.
public enum HeroContentPolicy {
    /// Browsing a show's children changes playback, not the subject of its page.
    public static func detailSubject(focused: MediaItem, root: MediaItem) -> MediaItem {
        root.kind == .series ? root : focused
    }

    public static func homeDescription(
        for item: HeroPresentation
    ) -> String? {
        item.tagline ?? item.overview
    }

    public static func detailDescription(
        focused: HeroPresentation,
        root: HeroPresentation
    ) -> String? {
        focused.overview ?? root.overview ?? root.tagline
    }

    public static func ratingBadge(
        focused: HeroPresentation,
        root: HeroPresentation
    ) -> MediaBadge? {
        focused.ratingBadge ?? root.ratingBadge
    }

    public static func genres(
        focused: HeroPresentation,
        root: HeroPresentation
    ) -> [String] {
        GenreDisplayFormatter.displayNames(
            for: focused.genres.isEmpty ? root.genres : focused.genres
        )
    }

    public static func ratings(
        focused: HeroPresentation,
        root: HeroPresentation,
        supplemental: [ExternalRating] = []
    ) -> [ExternalRating] {
        let existing = focused.ratings.isEmpty && focused.kind != .episode ? root.ratings : focused.ratings
        return supplemental.isEmpty ? existing : supplemental.mergedWithAuthoritative(existing)
    }

    /// Common Sense guidance covers the show, not an individual focused episode.
    public static func familyGuidanceAge(
        focused: HeroPresentation,
        root: HeroPresentation
    ) -> Double? {
        if root.kind == .series { return root.familyGuidanceAge }
        return focused.familyGuidanceAge ?? root.familyGuidanceAge
    }

    /// The hero is a preview; the complete genre list remains in the title's details.
    public static func compactDetailGenres(
        focused: HeroPresentation,
        root: HeroPresentation
    ) -> [String] {
        Array(genres(focused: focused, root: root).prefix(2))
    }

    public static func detailFacts(
        focused: HeroPresentation
    ) -> [String] {
        let genres = Set(
            GenreDisplayFormatter.displayNames(for: focused.genres)
        )
        return focused.metadataComponents.filter { !genres.contains($0) }
    }

    /// An empty result for a selected file is authoritative. Only nil permits
    /// the hero to fall back to another presentation of the title.
    public static func fileBadges(
        versions: [MediaVersion], selectedID: String?, itemBadges: [MediaBadge]
    ) -> [MediaBadge]? {
        if let selected = versions.first(where: { $0.id == selectedID }) ?? versions.first,
           versions.count > 1 || selected.sourceMetadata != nil {
            return selected.technicalBadges
        }
        return itemBadges.isEmpty ? nil : itemBadges
    }

    public static func technicalBadges(
        focused: HeroPresentation,
        root: HeroPresentation,
        override: [MediaBadge]? = nil
    ) -> [MediaBadge] {
        if let override {
            return override
        }
        return focused.technicalBadges.isEmpty
            ? root.technicalBadges
            : focused.technicalBadges
    }
}
