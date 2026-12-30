#if os(macOS)
import CoreModels
import EnginePlozzigenMac
import MediaDownloads
import SharedRendering
import SwiftUI

extension ContinueWatchingArtworkStyle {
    var macCardAspect: CGFloat {
        switch self {
        case .thumbnail: 16 / 9
        case .portraitPosters: ContinueWatchingCardShape.portraitAspectRatio
        case .logoAndArtwork: ContinueWatchingCardShape.aspectRatio
        }
    }
}

/// Editing a Home row is transactional, unlike editing preferences in Settings.
@MainActor
struct MacContinueWatchingDraft {
    private struct HomeSeed: HomeLibraryVisibilityStoring {
        let value: HomeLibraryVisibility
        func load() -> HomeLibraryVisibility { value }
        func save(_ visibility: HomeLibraryVisibility) {}
    }

    private struct CaptionSeed: CardCaptionSettingsStoring {
        let value: CardCaptionSettings
        func load() -> CardCaptionSettings { value }
        func save(_ settings: CardCaptionSettings) {}
    }

    let home: HomeLibraryVisibilityModel
    let cards: CardStyleSettingsModel

    init(library: MacLibrary) {
        home = HomeLibraryVisibilityModel(store: HomeSeed(value: library.home.visibility))
        cards = CardStyleSettingsModel(captionStore: CaptionSeed(value: library.cards.captions))
    }

    func apply(to library: MacLibrary) {
        guard library.active else { return }
        library.home.setContinueWatchingShowsSeriesArtwork(home.visibility.continueWatchingShowsSeriesArtwork)
        library.home.setContinueWatchingLayout(home.continueWatchingLayout)
        library.home.setContinueWatchingPlaybackDetails(home.continueWatchingPlaybackDetails)
        library.home.setContinueWatchingAction(home.continueWatchingAction)
        library.home.setMergeNextUpIntoContinueWatching(home.visibility.mergeNextUpIntoContinueWatching)
        library.cards.captions.setOverride(cards.captions.override(for: .continueWatching), for: .continueWatching)
    }
}

struct MacResumeSource: Hashable {
    let artwork: [ArtworkReference]
    let blurred: Bool
    let logos: [ArtworkReference]

    static func usesSeriesLogo(_ item: MediaItem, in area: ArtworkArea) -> Bool {
        item.kind == .episode && (area == .continueWatching || area == .playback)
    }

    init(item: MediaItem, style: ContinueWatchingArtworkStyle, spoilers: SpoilerSettings, settings: ArtworkSettings,
         area: ArtworkArea = .continueWatching) {
        let portrait = style == .portraitPosters
        let references: [ArtworkReference]
        if item.kind == .episode {
            references = style.showsSeriesArtwork ? item.seriesArtworkReferences(prefersPortrait: portrait)
                : item.artworkReferences(for: .episodeThumbnail)
        } else if portrait {
            references = item.artworkReferences(for: .poster)
        } else {
            let wide = settings.artworkReferences(for: item, placement: .landscapeCard, in: area)
            let backdrop = item.artworkReferences(for: .detailBackdrop, preferringLibrarySelection: true)
            let preferBackdrop = style == .logoAndArtwork && settings.prefersTextlessArtwork(in: area)
            references = (preferBackdrop ? backdrop + wide : wide + backdrop)
                + item.artworkReferences(for: .homeHero) + item.artworkReferences(for: .poster)
        }
        let protected = spoilers.shouldHideThumbnail(for: item)
        blurred = protected && !style.showsSeriesArtwork && spoilers.mode == .blur
        artwork = protected && !blurred ? item.protectedSeriesArtworkReferences(prefersPortrait: portrait) : references.uniqueArtwork
        // An episode's logo belongs to its series, not its hidden episode title.
        let candidates = style == .logoAndArtwork ? item.artworkReferences(for: .logo) : []
        logos = protected ? item.excludingEpisodeStills(from: candidates) : candidates
    }
}

struct MacResumeCardFace: View {
    let item: MediaItem
    let style: ContinueWatchingArtworkStyle
    let details: ContinueWatchingPlaybackDetails
    let showsCaption: Bool
    var reservesSubtitle = false
    var hidePlayback = false
    var area: ArtworkArea = .continueWatching
    var playerViewport: CGFloat?
    @Environment(MacSession.self) private var session
    @Environment(\.locale) private var locale

    var body: some View {
        let spacing: CGFloat = 7
        if let playerViewport {
            MacPlayerResumeSlot(viewport: playerViewport, aspect: style.macCardAspect, spacing: spacing) {
                artwork.anchorPreference(key: MacPlayerArtworkBounds.self, value: .bounds) { $0 }
                caption
            }
            .contentShape(.rect)
        } else {
            VStack(alignment: .leading, spacing: spacing) {
                artwork.aspectRatio(style.macCardAspect, contentMode: .fit)
                    .fixedSize(horizontal: false, vertical: true)
                    .anchorPreference(key: MacPlayerArtworkBounds.self, value: .bounds) { $0 }
                caption
            }
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(.rect)
        }
    }

    private var artwork: some View {
        let spoilers = session.spoilers
        let source = MacResumeSource(item: item, style: style, spoilers: spoilers,
                                     settings: session.viewer?.cards.artwork ?? .default, area: area)
        let series = item.kind == .episode ? item.parentTitle.flatMap { $0.isEmpty ? nil : $0 } : nil
        let title = series ?? spoilers.title(for: item)
        let hidden = style == .thumbnail && spoilers.shouldHideThumbnail(for: item)
        return Rectangle().fill(.quaternary)
            .overlay {
                MacPreferredArtwork(item: item, area: area, placements: placements,
                                    local: source.artwork) { candidates in
                    MacArtwork(candidates: candidates, blurred: source.blurred) { image, reference, unavailable in
                        let carriesTitle = !unavailable && reference.map { item.titleBearingArtwork.contains($0) } == true
                        MacLogoArtwork(item: item, area: area, local: source.logos,
                                       enabled: style == .logoAndArtwork && !carriesTitle) { logo, pending in
                            MacResumeArtwork(style: style, details: details, item: item, showsCaption: showsCaption,
                                             image: image, logo: logo, title: title, logoPending: pending,
                                             carriesTitle: carriesTitle, hidePlayback: hidePlayback || hidden,
                                             missingArtwork: unavailable, download: download)
                        }
                    }
                }
                .id(source)
                .transition(.identity)
            }
            .clipShape(CardGeometry.card)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var caption: some View {
        if showsCaption {
            let spoilers = session.spoilers
            let subtitle = item.posterCaptionSubtitle(showsRuntime: details == .progressOnly,
                                                      continueWatchingSpoilers: spoilers, locale: locale)
            VStack(alignment: .leading, spacing: 3) {
                item.posterCaptionText(spoilerSettings: spoilers).font(.headline).lineLimit(1, reservesSpace: true)
                if reservesSubtitle || subtitle != nil {
                    Text(verbatim: subtitle ?? " ").lineLimit(1, reservesSpace: true)
                        .foregroundStyle(.secondary).accessibilityHidden(subtitle == nil)
                }
            }
        }
    }

    private var placements: [ArtworkPlacement] {
        switch style {
        case .logoAndArtwork: [.detailBackdrop]
        case .portraitPosters: [item.kind == .episode ? .seriesPoster : .poster]
        case .thumbnail: [item.kind == .episode ? .episodeThumbnail : .landscapeCard]
        }
    }

    private var download: MediaDownloadBadgeState? {
        guard let owner = session.library?.source(item.sourceAccountID), let records = owner.downloads?.records,
              !records.isEmpty else { return nil }
        let match = records.first { record in
            record.snapshot.kind == item.kind && record.snapshot.sourceItemID == item.id
                && (item.selectedVersionID == nil || record.versionID == item.selectedVersionID)
                && owner.authorizes(record)
        }
        guard let record = match else { return nil }
        switch record.status {
        case .completed: return .completed
        case .preparing: return .inProgress(fraction: record.preparationFraction)
        case .downloading, .queued: return .inProgress(fraction: record.fractionCompleted)
        case .paused: return .paused(fraction: record.fractionCompleted)
        case .failed: return .failed
        }
    }
}

struct MacResumeArtwork: View {
    let style: ContinueWatchingArtworkStyle
    let details: ContinueWatchingPlaybackDetails
    let item: MediaItem
    let showsCaption: Bool
    let image: CGImage?
    let logo: MacPreparedLogo?
    let title: String // l10n:content — media title for artwork fallback
    var logoPending = false
    var carriesTitle = false
    var hidePlayback = false
    var missingArtwork = false
    var download: MediaDownloadBadgeState?
    @Environment(\.macReduceTransparency) private var reduceTransparency

    private var portraitBand: Bool { style == .portraitPosters && details == .detailed && !hidePlayback }

    var body: some View {
        ZStack {
            MacPosterReveal(image: image, unavailable: missingArtwork) { bitmap in
                if let bitmap {
                    let picture = Image(decorative: bitmap, scale: 1)
                    switch style {
                    case .logoAndArtwork:
                        ExtendedArtworkFill(image: picture)
                    case .portraitPosters where portraitBand:
                        ExtendedArtworkFill(image: picture, artworkAspectRatio: style.macCardAspect, sideCrop: 0,
                                            minimumReflectionShare: ContinueWatchingCardShape.portraitReflectionShare,
                                            progressivelyBlursReflection: !reduceTransparency)
                    default:
                        Color.clear.overlay { ArtworkFillImage(picture) }.clipped()
                    }
                } else if missingArtwork && showsCaption && style != .logoAndArtwork {
                    MediaArtworkPlaceholder(symbol: .init(for: item), cornerRadius: CardGeometry.radius)
                } else {
                    MediaArtworkSkeleton()
                }
            }
            if (style == .logoAndArtwork && !carriesTitle) || (missingArtwork && !showsCaption) {
                MacResumeWordmark(logo: logo, title: title, pending: logoPending, backdropPixels: image)
            }
            if !hidePlayback {
                MacResumeIndicators(style: style, details: details, item: item, showsCaption: showsCaption, download: download)
            }
        }
        .fittingPortraitPlaybackReflection(portraitBand)
        .clipShape(CardGeometry.card)
        .environment(\.colorScheme, .dark)
    }
}

struct MacResumeIndicators: View {
    let style: ContinueWatchingArtworkStyle
    let details: ContinueWatchingPlaybackDetails
    let item: MediaItem
    let showsCaption: Bool
    var download: MediaDownloadBadgeState?
    @Environment(\.plozzShowsProgressBars) private var progressBars
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 13

    var body: some View {
        let extended = style.showsSeriesArtwork
        let portraitBand = style == .portraitPosters && details == .detailed
        let progress = progressBars ? item.resumeProgressFraction : nil
        let qualifier = showsCaption ? nil : item.seasonEpisodeLabel
        let detailed = details == .detailed && (item.cardRuntimeText != nil || progress != nil
                                               || (extended && qualifier != nil))
        if detailed || progress != nil || download != nil {
            ZStack {
                MediaArtworkChromeScrim(top: false, bottom: true,
                    bottomStart: extended && detailed ? ContinueWatchingCardShape.scrimStart : 0.52,
                    bottomDepth: extended && detailed ? ContinueWatchingCardShape.scrimDepth : 0.78)
                GeometryReader { proxy in
                    let inset = min(12, proxy.size.width * 0.08)
                    HStack(spacing: 6) {
                        if detailed {
                            EpisodeWatchStatePill(item: item, showsWatched: false, showsBackground: false,
                                barWidth: min(38, proxy.size.width * 0.42), barHeight: 6, detailText: qualifier,
                                showsPlayGlyphWhenIdle: extended, spacing: portraitBand ? min(6, proxy.size.width * 0.025) : 8)
                                .fittingText(size: textSize, minimumBarWidth: portraitBand ? nil : 24)
                                .font(.body.weight(.semibold))
                        } else if let progress {
                            ResumeProgressCapsule(progress: progress, onLight: false, width: .infinity, height: 6, flexesToFitRow: true)
                        }
                        if detailed || progress == nil { Spacer(minLength: 0) }
                        if let download { MediaDownloadBadge(state: download, size: textSize + 6) }
                    }
                    .background {
                        if portraitBand {
                            GeometryReader { content in
                                Color.clear.preference(key: PortraitPlaybackHeightKey.self,
                                                       value: ceil(content.size.height) + inset + 4)
                            }
                        }
                    }
                    .padding(inset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
            }
        }
    }
}

#endif
