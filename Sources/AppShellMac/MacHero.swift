#if os(macOS)
import AppKit
import CoreModels
import CoreNetworking
import HeroKit
import HomeBrowseKit
import MetadataKit
import PlaybackSelectionKit
import SharedRendering
import SwiftUI

extension SpoilerSettings {
    func title(for item: MediaItem) -> String {
        shouldHideText(for: item) ? maskedTitle(for: item).macString(locale: .current) : item.title
    }
}

struct MacEpisodeArtwork: Equatable {
    let candidates: [ArtworkReference]
    let blurred: Bool
    private var refreshedCandidates: [ArtworkReference]?

    @MainActor init(hero item: MediaItem, session: MacSession, detail: Bool = false) {
        let settings = session.viewer?.cards.artwork ?? .default
        let candidates = settings.artworkReferences(for: item, placement: detail ? .detailBackdrop : .homeHero,
                                                     in: detail ? .details : .home)
        self.init(item, candidates: candidates, spoilers: session.spoilers)
        refreshedCandidates = session.library?.artwork.refreshed.resolve(self.candidates)
    }

    init(_ item: MediaItem, candidates: [ArtworkReference], spoilers: SpoilerSettings, portrait: Bool = false) {
        let hidden = spoilers.shouldHideThumbnail(for: item)
        blurred = hidden && spoilers.mode == .blur
        if hidden && spoilers.mode == .placeholder {
            self.candidates = item.protectedSeriesArtworkReferences(prefersPortrait: portrait)
        } else {
            self.candidates = candidates.uniqueArtwork
        }
    }
}

struct MacHeroPager: View {
    private typealias Metrics = HeroPagingIndicatorMetrics
    let index: Int
    let titles: [MediaItem]
    var spoilers: SpoilerSettings = .default
    var gauge = HeroGaugeState(fraction: 1, remaining: nil)
    let select: (MediaItem) -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: String?

    var body: some View {
        let dots = HeroPagingDots.layout(count: titles.count, index: index,
                                         maxVisible: Metrics.maxVisible, edgeShrink: Metrics.edgeShrink)
        HStack(spacing: 0) {
            ForEach(dots) { dot in
                let item = titles[dot.index]
                let selected = dot.index == index
                let width = selected ? Metrics.activeWidth : Metrics.dotSize
                let label = Text("\(dot.index + 1) of \(titles.count)") + Text(verbatim: ": \(spoilers.title(for: item))")
                Button {
                    select(item)
                } label: {
                    Capsule()
                        .fill(palette.primaryText.opacity(selected ? 0.28 : hovered == item.stablePresentationID ? 0.85 : 0.55))
                        .frame(width: width, height: Metrics.dotSize)
                        .overlay {
                            if selected {
                                MacHeroProgress(gauge: gauge, tint: palette.primaryText)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .scaleEffect(Metrics.scale(for: dot.size))
                        .frame(width: width + Metrics.dotSpacing, height: 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { inside in hovered = inside ? item.stablePresentationID : nil }
                .help(label)
                .accessibilityLabel(label)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: Metrics.morphDuration), value: index)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Hero item")
    }
}

private struct MacHeroSidebarExtension: ViewModifier {
    @Environment(\.macReduceTransparency) private var opaque
    @Environment(\.macEditingHome) private var editingHome
    let stillDetail: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26, *), stillDetail {
            // The system mirror loses its source as soon as Back removes the detail.
            // Reflect the same masked still inside the outgoing page, never a second player.
            content.background {
                if !opaque {
                    content.scaleEffect(x: -1, y: 1, anchor: .leading)
                }
            }
        } else if #available(macOS 26, *) {
            content.backgroundExtensionEffect(isEnabled: !opaque && !editingHome)
        } else {
            content
        }
    }
}

private struct MacHeroPull: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.macEditingHome) private var editingHome

    func body(content: Content) -> some View {
        let stationary = reduceMotion
        let editing = editingHome
        content.visualEffect { artwork, geometry in
            let pull = editing ? 0 : max(0, geometry.frame(in: .scrollView(axis: .vertical)).minY)
            // Extend the masked artwork only; text and buttons keep their native scroll positions.
            let scale = 1 + (stationary ? 0 : pull / max(1, geometry.size.height))
            return artwork
                .scaleEffect(scale, anchor: .bottom)
                .offset(y: stationary ? -pull : (pull > 0 ? -2 : 0))
        }
    }
}

private struct MacHeroReadyTitle: PreferenceKey {
    static let defaultValue: MediaItem? = nil
    static func reduce(value: inout MediaItem?, nextValue: () -> MediaItem?) { value = value ?? nextValue() }
}

extension EnvironmentValues {
    @Entry var macHeroRevealed: Bool?
}

struct MacHeroEntrance: ViewModifier {
    static let rise: CGFloat = 10
    var ready = true
    var animatesArrival = true
    @State private var arrived = false
    @Environment(\.macHeroRevealed) private var revealed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shown = revealed.map { $0 && ready && (arrived || !animatesArrival) } ?? true
        content
            .geometryGroup()
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : Self.rise)
            .animation(reduceMotion ? nil : MacDetail.revealAnimation, value: shown)
            .onAppear { arrived = true }
    }
}

struct MacPageEntrance: ViewModifier {
    var ready = true
    @State private var revealed = false
    @Environment(\.macDetailRevealDeadline) private var deadline

    func body(content: Content) -> some View {
        content
            .environment(\.macHeroRevealed, revealed)
            .task(id: ready) {
                guard !revealed else { return }
                if !ready { guard (try? await Task.sleep(for: deadline)) != nil else { return } }
                revealed = true
            }
    }
}

struct MacHero: View {
    @Environment(\.macEditingHome) private var editingHome
    @Environment(\.supplementalRatings) private var supplementalRatings
    let item: MediaItem
    let detail: Bool
    var detailWidth: CGFloat = .infinity
    var libraryTarget: MediaItem?
    var movieUnavailable = false
    var version: MediaVersion?
    var quality: StreamingQuality?
    var detailActions: MacDetailActions?
    var awaitingDetail = false
    var awaitingContent = false
    var awaitingText = false
    var awaitingCredits = false
    var playTarget: MediaItem?
    var scheduleLine: LocalizedStringResource?
    var onReveal: () -> Void = {}
    var preparedBackdrop: MacHeroPicture?
    var pager: MacHeroPager?
    var slide: MacHeroSlide?
    var ambientEnabled = false
    var foregroundVisible = true
    var finishSlide: ((MacHeroSlide) -> Void)?
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.macDetailRevealDeadline) private var revealDeadline
    @State private var readyTitle: MediaItem?
    @State private var revealed = false
    @Environment(\.macOpenHomeHero) private var openHomeHero
    @Environment(\.macOpeningHero) private var openingHero
    @Environment(\.macHeroScroll) private var heroScroll
    @Environment(\.locale) private var locale

    static func detailHeight(width: CGFloat, viewport: CGFloat) -> CGFloat {
        // Keep some of the next section in view. A tall, narrow window shouldn't
        // zoom a landscape backdrop to fill the entire height of the window.
        let available = max(1, viewport - DesktopHomeHero.minimumPeek)
        return min(LandscapeDetailHero.height(in: available), max(440, width * 9 / 16))
    }

    var body: some View {
        let artwork = MacEpisodeArtwork(hero: item, session: session, detail: detail)
        let fromHome = detail && openingHero != nil
        let seed = fromHome ? openingHero?.seed?.image(for: item, session: session, locale: locale) : nil
        // The sparse slide can nominate a cached alternate that the full title never uses.
        let loading: MacPreferredArtworkLoading = if preparedBackdrop != nil || (fromHome && awaitingDetail) {
            .skipLookup
        } else {
            fromHome ? .waitForSelection : .showLibraryWhilePending
        }
        MacPreferredArtwork(item: item, area: detail ? .details : .home,
                            placements: [detail ? .detailBackdrop : .homeHero], local: artwork.candidates,
                            loading: loading) { candidates in
            MacArtwork(candidates: candidates, maxPixels: 2560, blurred: artwork.blurred, prefersLandscape: true) { bitmap, reference, _ in
                let selected = preparedBackdrop ?? MacHeroPicture(bitmap, reference)
                stage(picture: selected ?? seed)
            }
        }
    }

    private func stage(picture: MacHeroPicture?) -> some View {
        // Keep the stage and actions aligned even after the detail replaces the opening bitmap.
        let usesHomeLayout = !detail || openingHero != nil
        let spoilers = session.spoilers
        let target = libraryTarget ?? item
        let trailer = session.ambient.trailer
        let showingTrailer = ambientEnabled && slide == nil &&
            trailer.showsVideo(on: detail ? .detail : .home, itemID: target.stablePresentationID)
        let openingPicture = showingTrailer || slide != nil ? nil : picture
        let hero = session.viewer?.hero.effectiveSettings ?? .default
        let preferences = detail ? session.viewer?.detailPage.settings ?? .default : hero.ratingPreferences
        let logoSize = detail ? preferences.logoSize : hero.logoSize
        let textSize = detail ? preferences.textSize : hero.textSize
        let hidesRatings = detail ? spoilers.shouldHideRatings(for: item) : !hero.shouldShowRatings(for: item, spoilerSettings: spoilers)
        let ratings = preferences.headerRatings(
            from: detail && !supplementalRatings.isEmpty ? supplementalRatings.mergedWithAuthoritative(item.ratings) : item.ratings,
            kind: item.kind, isAnime: item.isAnimeForPresentation,
            hidesRatings: hidesRatings
        )
        let awaiting = !revealed && (awaitingContent || readyTitle != target)
        return Color.clear
            .containerRelativeFrame(.vertical) { height, _ in
                usesHomeLayout ? MacHomeEditor.heroHeight(in: height, editing: editingHome)
                    : Self.detailHeight(width: detailWidth, viewport: height)
            }
            .overlay {
                let scrimScale = textSize.scrimHeightScale(logoSize: logoSize, descriptionLines: detail ? 3 : 2)
                if detail && !showingTrailer {
                    // An empty opening item can still acquire artwork from the full detail response.
                    MacPosterReveal(image: picture?.bitmap, unavailable: false) { bitmap in
                        if let bitmap {
                            backdrop(Image(decorative: bitmap, scale: 1), reference: picture?.reference,
                                     showingTrailer: false, scrimScale: scrimScale)
                        }
                    }
                } else if picture != nil || slide != nil || showingTrailer {
                    backdrop(picture?.image, showingTrailer: showingTrailer, scrimScale: scrimScale)
                }
            }
            .modifier(MacHeroPull())
            .background {
                if usesHomeLayout, let heroScroll {
                    MacHeroScrollMarker(scroll: heroScroll, detail: detail)
                }
            }
            .allowsHitTesting(false)
            .overlay {
                if !detail, openHomeHero != nil, slide == nil, picture != nil || showingTrailer {
                    detailsButton(target: target, picture: openingPicture) {
                        Color.clear.contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: 32) {
                    VStack(alignment: .leading, spacing: 12) {
                        let credits = hero.discoveryAttributionSources(for: item)
                        if !detail, !credits.isEmpty {
                            Text(verbatim: credits.map(\.displayName).joined(separator: " · ")).font(.subheadline)
                        }
                        MacHeroMetadata(item: target, detail: detail, spoilers: spoilers,
                                        ratings: ratings, logoSize: logoSize, textSize: textSize, version: version,
                                        awaitingText: awaitingDetail || awaitingText, playTarget: playTarget, scheduleLine: scheduleLine,
                                        familyGuidanceAge: preferences.headerFamilyGuidanceAge(
                                            from: item.familyGuidance?.recommendedAge, hidesRatings: hidesRatings),
                                        backdrop: picture?.bitmap)
                        HStack(spacing: MacHeroButton.spacing) {
                            if !movieUnavailable, [.movie, .episode, .video, .series, .season].contains(target.kind),
                               target.heroCTA(seerConnected: false) == .play, !target.opensExternalSource, !target.isUpcomingUnaired {
                                MacHeroPlay(item: target, detail: detail, version: version, quality: quality,
                                            versionPicker: detailActions?.versionPicker, playTarget: playTarget)
                                    .id(target.stablePresentationID)
                                    .modifier(MacHeroEntrance())
                            }
                            if detail {
                                if let detailActions {
                                    detailActions.modifier(MacHeroEntrance())
                                }
                            } else {
                                if let owner = session.library?.source(item.sourceAccountID), owner.supportsFavorites,
                                   item.sourceAccountID != nil || owner.canToggleFavorite(item),
                                   [.movie, .series].contains(item.watchlistSubject.kind),
                                   owner.universal != nil || owner.provider.kind != .plex || item.providerIDs["PlexGuid"] != nil || item.seriesID != nil {
                                    MacHeroWatchlist(owner: owner, item: item).id(item.stablePresentationID)
                                        .fixedSize()
                                }
                                detailsButton(target: target, picture: openingPicture) {
                                    Label("Details", systemImage: "info.circle")
                                }
                                .modifier(MacHeroButton(.icon))
                                .labelStyle(.iconOnly)
                                .help("Details")
                                .fixedSize()
                            }
                        }
                        .environment(\.macHeroControlSize, MacHeroButtonMetrics.controlSize)
                        .opacity(editingHome ? 0 : 1)
                        .overlay(alignment: .leading) {
                            if editingHome {
                                Label { Text("Edit \(Text("Hero"))") } icon: { Image(systemName: "pencil") }
                                    .font(.headline)
                            }
                        }
                        .layoutPriority(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if detail, detailWidth >= 920, !spoilers.shouldHideText(for: target) {
                        let width = min(280, detailWidth * 0.24)
                        if awaitingCredits {
                            Color.clear.frame(width: width, height: 0)
                        } else {
                            MacHeroCredits(item: target, textSize: textSize, width: width)
                        }
                    }
                }
                .padding(.horizontal, editingHome ? MacPageLayout.spacing : MacPageLayout.inset)
                .padding(.bottom, usesHomeLayout ? 40 : 24)
                .opacity(foregroundVisible ? 1 : 0)
                .environment(\.macHeroRevealed, detail ? revealed : nil)
                .onPreferenceChange(MacHeroReadyTitle.self) { readyTitle = $0 }
                .allowsHitTesting(slide == nil)
                .accessibilityHidden(slide != nil)
            }
            .overlay(alignment: .bottom) { pager.opacity(editingHome ? 0 : 1) }
            .task(id: awaiting) {
                guard detail, !revealed else { return }
                if awaiting { guard (try? await Task.sleep(for: revealDeadline)) != nil else { return } }
                revealed = true
                onReveal()
            }
            .modifier(MacHeroAmbient(item: target, detail: detail, enabled: ambientEnabled && slide == nil))
    }

    @ViewBuilder private func detailsButton<Content: View>(
        target: MediaItem, picture: MacHeroPicture?, @ViewBuilder label: () -> Content
    ) -> some View {
        if let openHomeHero {
            Button {
                let opening = MacHeroOpening(libraryTarget == nil ? picture : nil, item: item, session: session, locale: locale)
                openHomeHero(target, opening)
            } label: { label() }
        } else {
            NavigationLink(value: MacTitleRoute(item: target, opensSeries: true)) { label() }
        }
    }

    private func backdrop(_ image: Image?, reference: ArtworkReference? = nil,
                          showingTrailer: Bool, scrimScale: CGFloat) -> some View {
        ZStack {
            if let slide {
                MacSlidingBackdrop(slide: slide, outgoing: image) { finishSlide?(slide) }.id(slide.id)
            } else if let image {
                if let reference {
                    // Add the two complementary opacities before applying the common scrim and mirror.
                    // An ordinary source-over dissolve briefly shows the page behind both images.
                    ZStack {
                        DesktopHomeHero.artwork(image)
                            .blendMode(.plusLighter)
                            .transition(.opacity)
                            .id(reference)
                    }
                    .compositingGroup()
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: reference)
                } else {
                    DesktopHomeHero.artwork(image)
                }
            }
            if showingTrailer, let player = session.ambient.trailer.player {
                MacTrailerLayer(surface: player.surface)
            }
        }
        .overlay {
            HeroLegibilityScrim.landscape(isLight: palette.isLight, extendsArtwork: true,
                                         wash: contrast == .increased ? 0.36 : 0.12)
                .environment(\.heroScrimHeightScale, scrimScale)
        }
        .mask {
            HeroArtworkFade.gradient(isLight: palette.isLight, start: HeroArtworkFade.start(isLight: palette.isLight))
        }
        .clipShape(.rect(cornerRadius: editingHome ? CardGeometry.radius : 0))
        .modifier(MacHeroSidebarExtension(stillDetail: detail && !showingTrailer && slide == nil))
        .accessibilityHidden(true)
    }
}

extension MediaItem {
    func keepingHeroText(of shown: MediaItem?) -> MediaItem {
        guard let shown else { return self }
        var item = self
        if !shown.title.isEmpty { item.title = shown.title }
        if shown.overview?.isEmpty == false { item.overview = shown.overview }
        if !shown.taglines.isEmpty { item.taglines = shown.taglines }
        if !shown.genres.isEmpty { item.genres = shown.genres }
        return item
    }
}

struct MacHeroCopy {
    let title: String // l10n:content — resolved media title
    let summary: String?
    let details: String
    let genres: String
    var facts: String { [details, genres].filter { !$0.isEmpty }.joined(separator: "  ·  ") }
    let logoReferences: [ArtworkReference]

    static func formats(for item: MediaItem, version: MediaVersion?) -> [MediaBadge] {
        guard [.movie, .episode, .video].contains(item.kind),
              item.locallyValidatedPlayableSource, !item.opensExternalSource else { return [] }
        let versions = PlayerVersionSelection.versions(for: item)
        if let version {
            // A file with no reported formats must not inherit the default file's badges.
            return versions.contains(version) ? version.technicalBadges : []
        }
        if let id = item.selectedVersionID {
            return versions.first {
                $0.id == id || PlayerVersionSelection.isSelected($0, item: item, mediaSourceID: id)
            }?.technicalBadges ?? []
        }
        guard let first = versions.first else {
            return item.versions.isEmpty ? item.technicalBadges : []
        }
        if versions.count > 1 || item.versions.count > 1 || first.sourceMetadata != nil
            || (first.sourceItemID ?? item.id) != item.id {
            return first.technicalBadges
        }
        let badges = item.technicalBadges
        return badges.isEmpty ? first.technicalBadges : badges
    }

    static func safeMetadata(_ item: MediaItem) -> MediaItem {
        var metadata = item
        if let runtime = item.runtime, !runtime.isFinite || runtime >= Double(Int.max) { metadata.runtime = nil }
        return metadata
    }

    init(item: MediaItem, detail: Bool, spoilers: SpoilerSettings) {
        let hidden = spoilers.shouldHideText(for: item)
        if hidden {
            title = item.parentTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? HeroPresentation.normalizedTitle(for: item) : spoilers.title(for: item)
        } else {
            title = detail ? item.title : HeroPresentation.normalizedTitle(for: item)
        }
        logoReferences = hidden ? [] : item.artworkReferences(for: .logo)

        let metadata = Self.safeMetadata(item)
        details = ([item.seasonEpisodeLabel].compactMap { $0 } + metadata.metadataComponents(maxGenres: 0))
            .joined(separator: "  ·  ")
        genres = hidden ? "" : GenreDisplayFormatter.displayNames(for: Array(item.genres.prefix(3))).joined(separator: "  ·  ")

        let candidates: [String?]
        if hidden {
            candidates = []
        } else if detail {
            candidates = [item.overview, item.tagline]
        } else {
            let presentation = HeroPresentation(item: metadata, artworkStyle: .landscape, surface: .home)
            candidates = [HeroContentPolicy.homeDescription(for: presentation)]
        }
        summary = candidates.lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }.map { $0.contains("[") ? $0.overviewPlainText : $0 }
    }
}

private struct MacHeroCredits: View {
    let item: MediaItem
    let textSize: HeroTextSize
    let width: CGFloat
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .subheadline) private var pointSize: CGFloat = 13

    var body: some View {
        let root = HeroPresentation(item: MacHeroCopy.safeMetadata(item), artworkStyle: .landscape, surface: .detail)
        let stars = !root.isAnime && [.movie, .series].contains(root.kind) ? root.starringNames : []
        let directors = !root.isAnime && root.kind == .movie ? root.directorNames : []
        let studios = root.isAnime ? root.studios : []
        let material = root.isAnime ? root.sourceMaterial : nil
        if !stars.isEmpty || !directors.isEmpty || !studios.isEmpty || material != nil {
            VStack(alignment: .leading, spacing: 7) {
                credit("Starring", stars)
                credit("Director", directors)
                credit("Studio", studios)
                if let material { credit("Based on", [material]) }
            }
            .font(.system(size: pointSize * textSize.scale, weight: .medium))
            .frame(width: width, alignment: .trailing)
            .shadow(color: (palette.isLight ? Color.white : .black).opacity(0.65), radius: 3, y: 1)
            .allowsHitTesting(false)
            .modifier(MacHeroEntrance())
        }
    }

    @ViewBuilder private func credit(_ label: LocalizedStringResource, _ names: [String]) -> some View {
        if !names.isEmpty {
            (Text(label).foregroundStyle(palette.secondaryText) + Text(verbatim: " " + names.formatted()).foregroundStyle(palette.primaryText))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct MacHeroMetadata: View {
    let item: MediaItem
    let detail: Bool
    let spoilers: SpoilerSettings
    let ratings: [ExternalRating]
    let logoSize: HeroLogoSize
    let textSize: HeroTextSize
    var version: MediaVersion?
    var awaitingText = false
    var playTarget: MediaItem?
    var scheduleLine: LocalizedStringResource?
    var familyGuidanceAge: Double?
    var backdrop: CGImage?
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize = MacPageLayout.heroTitleSize
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 15

    var body: some View {
        let copy = MacHeroCopy(item: item, detail: detail, spoilers: spoilers)
        let font = Font.system(size: bodySize * textSize.scale)
        let formats = MacHeroCopy.formats(for: playTarget ?? item, version: version)
        let copyWidth = detail ? 480 : max(420, 320 * logoSize.scale)
        VStack(alignment: .leading, spacing: 9) {
            if let scheduleLine {
                let shape = RoundedRectangle(cornerRadius: 8 * textSize.scale, style: .continuous)
                Text(scheduleLine).font(font.weight(.semibold))
                    .padding(.horizontal, 10 * textSize.scale)
                    .padding(.vertical, 5 * textSize.scale)
                    .background(.regularMaterial, in: shape)
                    .overlay { shape.stroke(palette.primaryText.opacity(0.16)) }
                    .accessibilityIdentifier("detail-schedule")
                    .modifier(MacHeroEntrance())
            }
            MacHeroWordmark(item: item, area: detail ? .details : .home, title: copy.title,
                            candidates: copy.logoReferences, size: logoSize, backdrop: backdrop,
                            showsLogo: !spoilers.shouldHideText(for: item))
                .id(item.stablePresentationID)
                .frame(maxWidth: copyWidth, alignment: .leading)
                .font(.system(size: titleSize * textSize.scale, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            let certificate = showsContentRatings ? item.ratingBadge : nil
            if certificate != nil || !copy.genres.isEmpty {
                HStack(spacing: 10) {
                    if let badge = certificate {
                        MacHeroCertificate(badge: badge, scale: textSize.scale * 0.8)
                            .layoutPriority(1)
                    }
                    if !copy.genres.isEmpty {
                        Text(verbatim: copy.genres).font(font.weight(.medium)).help(copy.genres)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: copyWidth, alignment: .leading)
                .modifier(MacHeroEntrance())
            } else if awaitingText, [.movie, .series].contains(item.kind), !spoilers.shouldHideText(for: item) {
                // Sparse listings often omit genres. Keep the wordmark clear of the incoming line.
                Text(verbatim: " ").font(font.weight(.medium)).hidden()
            }
            if let summary = copy.summary {
                MacHeroOverview(title: copy.title, summary: summary, font: font,
                                lines: textSize.descriptionLineLimit(base: detail ? 3 : 2))
                    .frame(maxWidth: copyWidth, alignment: .leading)
                    .modifier(MacHeroEntrance())
            }
            MacHeroBadges(ratings: ratings, familyGuidanceAge: familyGuidanceAge,
                          formats: formats,
                          textSize: textSize, facts: copy.details)
                .font(.system(size: bodySize * textSize.scale * 0.84, weight: .medium))
                .opacity(0.85)
                .modifier(MacHeroEntrance())
        }
        .heroFactArrivals(ratings: ratings, familyGuidanceAge: familyGuidanceAge, badges: formats,
                          rise: MacHeroEntrance.rise, animation: MacDetail.revealAnimation)
        .foregroundStyle(palette.primaryText)
        .shadow(color: (palette.isLight ? Color.white : .black).opacity(0.65), radius: 3, y: 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MacHeroOverview: View {
    let title: String // l10n:content — media title
    let summary: String
    let font: Font
    let lines: Int
    @State private var visibleHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0
    @State private var moreWidth: CGFloat = 0
    @State private var expanded = false

    var body: some View {
        let text = Text(verbatim: summary).font(font).lineSpacing(2)
        let truncated = visibleHeight > 0 && fullHeight > visibleHeight + 1
        text.lineLimit(lines)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
            .background {
                text.fixedSize(horizontal: false, vertical: true).hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
            }
            .mask {
                if truncated {
                    InlineOverviewTailMask(moreWidth: moreWidth, lineCount: lines)
                } else {
                    Rectangle()
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if truncated {
                    Button("More") { expanded = true }
                        .buttonStyle(.plain).font(font.weight(.semibold))
                        .padding(.leading, 12)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { moreWidth = $0 }
                }
            }
            .sheet(isPresented: $expanded) {
                VStack(spacing: 16) {
                    MacSheetHeader(title: Text(verbatim: title), back: nil) { EmptyView() }
                    ScrollView {
                        text.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                .padding(20).frame(width: 500, height: 320)
                .macSheetSurface()
            }
            .onChange(of: summary) { expanded = false }
    }
}

struct MacHeroWordmark: View {
    let item: MediaItem
    let area: ArtworkArea
    let title: String // l10n:content — fallback for provider artwork
    let candidates: [ArtworkReference]
    let size: HeroLogoSize
    let backdrop: CGImage?
    var showsLogo = true
    @Environment(\.macHeroRevealed) private var revealed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let backgrounds = MacWordmarkSamples<HeroBackgroundSample> {
        ArtworkToneSampler.background($0, region: CGRect(x: 0, y: 0.28, width: 0.5, height: 0.4))
    }

    var body: some View {
        MacLogoArtwork(item: item, area: area, local: candidates, enabled: showsLogo) { logo, pending in
            let background = Self.backgrounds.sample(for: logo == nil ? nil : backdrop)
            ZStack(alignment: .bottomLeading) {
                if let logo {
                    MacWordmarkImage(logo: logo, bounds: CGSize(width: 320 * size.scale, height: 90 * size.scale),
                                     background: background?.value, hero: true)
                } else if !pending {
                    Text(verbatim: title).lineLimit(2).minimumScaleFactor(0.7)
                }
            }
            .frame(maxWidth: .infinity, alignment: .bottomLeading)
            .frame(height: 90 * size.scale, alignment: .bottomLeading)
            .animation(reduceMotion || revealed != nil || logo == nil ? nil : MacDetail.revealAnimation, value: logo != nil)
            .modifier(MacHeroEntrance(ready: !pending))
            .task(id: background.map(ObjectIdentifier.init)) { await background?.resolve() }
            .preference(key: MacHeroReadyTitle.self, value: pending ? nil : item)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .help(title)
    }
}

struct MacPreparedLogo: Sendable {
    let image: CGImage
    let tone: ResolvedLogoTone

    @MainActor static let samples = MacWordmarkSamples<Self> { image in
        HeroLogoBitmap.prepare(image).map { Self(image: $0.image, tone: $0.tone) }
    }
}

struct MacLogoArtwork<Content: View>: View {
    let item: MediaItem
    let area: ArtworkArea
    let local: [ArtworkReference]
    var enabled = true
    @ViewBuilder let content: (MacPreparedLogo?, Bool) -> Content
    @Environment(MacSession.self) private var session
    @Environment(\.locale) private var locale

    private struct Request: Equatable {
        let owner: UUID
        let candidates: [ArtworkReference]
        let lookup: MacArtworkLookup?
        let onlineFirst: Bool
    }
    @State private var resolved: (request: Request, reference: ArtworkReference, logo: MacPreparedLogo)?
    @State private var unavailable: Request?

    var body: some View {
        let library = session.library
        let request = library.flatMap { owner -> Request? in
            let seriesLogo = MacResumeSource.usesSeriesLogo(item, in: area)
            guard enabled, owner.active, !owner.viewer.cards.artwork.usesPlainTextTitles,
                  seriesLogo || !session.spoilers.shouldHideText(for: item) else { return nil }
            for case let .networkFile(file) in local {
                guard owner.shares?.artwork.owner(for: file, in: owner) != nil else { return nil }
            }
            let lookup = MacArtworkLookup.lookup(item, area: area, placements: [.logo], local: local,
                                                 session: session, locale: locale)
            guard !local.isEmpty || lookup != nil else { return nil }
            let settings = session.viewer?.cards.artwork ?? .default
            return Request(owner: owner.artwork.id, candidates: owner.artwork.refreshed.resolve(local), lookup: lookup,
                           onlineFirst: lookup != nil && settings.prefersOnlineArtwork(in: area, placement: .logo))
        }
        let cached = request.flatMap { request -> MacPreparedLogo? in
            guard !request.onlineFirst, let first = request.candidates.first else { return nil }
            return MacPreparedLogo.samples.sample(for: library?.artwork.cachedBitmap(first, maxPixels: 920, blurred: false))?.value
        }
        let logo = resolved.flatMap { current -> MacPreparedLogo? in
            guard let request, request.owner == current.request.owner,
                  request.onlineFirst == current.request.onlineFirst else { return nil }
            if current.request == request { return current.logo }
            guard unavailable != request else { return nil }
            guard request.lookup == current.request.lookup, request.candidates.contains(current.reference) else { return nil }
            return current.logo
        } ?? cached
        // A caption can have no children until the lookup finishes. Keep its task mounted.
        ZStack { content(logo, logo == nil && request != nil && unavailable != request) }
            .task(id: request) { await resolve(request, in: library) }
    }

    private func resolve(_ request: Request?, in library: MacLibrary?) async {
        guard let request, let library else { resolved = nil; unavailable = nil; return }
        guard resolved?.request != request else { return }
        unavailable = nil
        let online: (@Sendable () async -> URL?)? = request.lookup.map { lookup in
            { @MainActor @Sendable [session, item, area] in
                await session.metadata.onlineArtwork(for: item, placements: [.logo],
                    language: lookup.locale, session: session, area: area)
            }
        }
        let selection: LogoResolver.Selection<MacPreparedLogo>? = await LogoResolver.resolve(
            library: request.candidates, prefersOnline: request.onlineFirst, online: online
        ) { @MainActor [session] reference in
            guard session.library === library, library.active else { return .stop }
            do {
                let image = try await library.artwork.image(reference: reference, maxPixels: 920, library: library)
                let sample = MacPreparedLogo.samples.sample(for: image)
                await sample?.resolve()
                guard let prepared = sample?.value else { return .unavailable }
                return .ready(prepared)
            } catch is CancellationError {
                return .stop
            } catch {
                guard !Task.isCancelled, session.library === library, library.active else { return .stop }
                PlozzLog.networking.error("Mac logo unavailable.")
                if (error as? AppError) == .unauthorized || (error as? AppError) == .accessRestricted { return .stop }
                return .unavailable
            }
        }
        guard !Task.isCancelled, session.library === library, library.active else { return }
        if let selection {
            resolved = (request, selection.reference, selection.logo)
        } else {
            unavailable = request
        }
    }
}

struct MacHeroButton: ViewModifier {
    static let spacing: CGFloat = 6
    static let circleDiameter: CGFloat = 34
    enum Kind { case play, secondary, icon, menu }
    let kind: Kind
    @Environment(\.themePalette) private var palette
    @Environment(\.macReduceTransparency) private var opaque
    @Environment(\.macHeroControlSize) private var controlSize

    init(_ kind: Kind) { self.kind = kind }

    func body(content: Content) -> some View {
        styled(content)
            .controlSize(controlSize)
            .buttonBorderShape(kind == .play || kind == .secondary ? .capsule : .circle)
            .font(MacHeroButtonMetrics.font)
            .lineLimit(1)
            // Native circle layout widths vary with the symbol, even when the bezels match.
            .frame(width: kind == .icon && controlSize == .extraLarge ? Self.circleDiameter : nil)
    }

    @ViewBuilder private func styled(_ content: Content) -> some View {
        if #available(macOS 26, *), !opaque {
            switch kind {
            case .play:
                content.buttonStyle(.glassProminent).tint(palette.accent)
            case .menu:
                content.menuStyle(.button).buttonStyle(GlassMenuTrigger()).tint(nil)
            case .icon, .secondary:
                content.buttonStyle(.glass).tint(nil)
            }
        } else if kind == .play {
            content.buttonStyle(.borderedProminent).tint(palette.accent)
        } else if kind == .menu {
            content.menuStyle(.button).buttonStyle(.bordered)
        } else {
            content.buttonStyle(.bordered)
        }
    }

    // Menu otherwise draws its own bezel. Size the trigger itself so the whole glass circle opens it.
    @available(macOS 26, *)
    private struct GlassMenuTrigger: ButtonStyle {
        @Environment(\.controlSize) private var controlSize

        func makeBody(configuration: Configuration) -> some View {
            let diameter: CGFloat = controlSize == .extraLarge ? MacHeroButton.circleDiameter : 28
            configuration.label
                .frame(width: diameter, height: diameter)
                .contentShape(.circle)
                .glassEffect(.regular.interactive(), in: .circle)
        }
    }
}

struct MacHeroVersionPicker: View {
    let library: MacLibrary
    let item: MediaItem
    let versions: [MediaVersion]
    @Binding var versionID: String?
    @Environment(MacSession.self) private var session

    var body: some View {
        Picker("Version", selection: $versionID) {
            if let mode = library.playback.settings.versionSelectionMode {
                Text(mode.title).tag(String?.none)
            } else {
                Text("Choose on first play").tag(String?.none)
            }
            ForEach(Array(versions.enumerated()), id: \.element.id) { index, version in
                if !session.spoilers.shouldHideText(for: item), let label = version.displayLabel {
                    Text(verbatim: label).tag(Optional(version.id))
                } else {
                    Text("Version \(index + 1)").tag(Optional(version.id))
                }
            }
        }.pickerStyle(.inline).labelsHidden()
    }
}

struct MacHeroPlay: View {
    let item: MediaItem
    let detail: Bool
    let version: MediaVersion?
    let quality: StreamingQuality?
    var versionPicker: MacHeroVersionPicker?
    var playTarget: MediaItem?
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @Environment(\.appearsActive) private var active
    @Environment(\.macPlaylistOrigin) private var playlistOrigin
    @Environment(\.macDownloadOrigin) private var downloadOrigin
    @State private var resolver = MacHeroPlayback()
    @State private var requested = false

    var body: some View {
        let container = item.kind.needsPlaybackTargetResolution
        let target = container ? MacHeroPlayback.knownTarget(for: item, session: session) ?? playTarget ?? item : item
        let extensionWidth = versionPicker == nil ? 0 : MacHeroButtonMetrics.height
        HStack(spacing: 0) {
            // Extend only the native button's bezel under the separate menu target.
            Button(action: play) {
                MacHeroPlayLabel(item: target, lightButton: lightButton)
                    .padding(.horizontal, 6)
                    .opacity(requested ? 0 : 1)
                    .overlay { if requested { ProgressView().controlSize(.small) } }
                    .padding(.trailing, extensionWidth)
            }
            .modifier(MacHeroButton(.play))
            .padding(.trailing, -extensionWidth)
            .contentShape([.interaction, .accessibility], .rect)
            .accessibilityIdentifier(detail ? "detail-hero-play" : "home-hero-play")
            if let versionPicker {
                Menu {
                    versionPicker
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.caption.bold())
                        .frame(width: MacHeroButtonMetrics.height, height: MacHeroButtonMetrics.height)
                        .overlay(alignment: .leading) {
                            Rectangle().opacity(0.3).frame(width: 1, height: 18)
                        }
                        .contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .foregroundStyle(lightButton ? Color.black : Color.white)
                .accessibilityLabel("Version")
                // AppKit otherwise reuses the split menu's previous checkmark.
                .id(version?.id)
            }
        }
        .layoutPriority(versionPicker == nil ? 0 : 1)
        .disabled(requested)
        .task(id: requested) {
            guard requested else { return }
            defer { requested = false }
            await resolver.play(item, session: session, quality: quality, detail: detail)
        }
    }

    private var lightButton: Bool { active ? !palette.isLight : palette.isLight }

    private func play() {
        if let origin = downloadOrigin, origin.matches(item, version: version) {
            Task { await origin.downloads.play(origin.record, session: session) }
        } else if item.kind.needsPlaybackTargetResolution {
            requested = true
        } else {
            session.play(item, version: version, quality: quality, playlistOrigin: playlistOrigin)
        }
    }
}

private struct MacHeroPlayLabel: View {
    let item: MediaItem
    let lightButton: Bool

    var body: some View {
        HStack {
            Image(systemName: "play.fill")
            if let progress = item.resumeProgressFraction, let remaining = item.resumeRemainingText {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        ResumeProgressCapsule(progress: progress, onLight: lightButton, width: 40, height: 5)
                        if let episode = item.seasonEpisodeLabel {
                            Text(verbatim: "\(episode) · \(remaining)").monospacedDigit()
                        } else {
                            Text(verbatim: remaining).monospacedDigit()
                        }
                    }.fixedSize()
                    Text("Resume")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Resume")
                .accessibilityValue(Text("\(remaining) left"))
            } else {
                Text(item.playActionTitle)
                if let episode = item.seasonEpisodeLabel { Text(verbatim: episode).monospacedDigit() }
            }
        }
        .accessibilityElement(children: .combine)
        .lineLimit(1)
    }
}

struct MacHeroWatchlist: View {
    private struct Load: Equatable {
        let root: UUID?
        let owner: UUID
        let favorite: Bool
        let retry: UUID
    }

    let owner: MacLibrary
    let item: MediaItem
    @Environment(MacSession.self) private var session
    @State private var resolved: MediaItem?
    @State private var pendingChange: MediaItem?
    @State private var failed = false
    @State private var retry = UUID()

    var body: some View {
        let saved = resolved?.isFavorite ?? false
        let action: MediaItemAction = saved ? .removeFromWatchlist : .addToWatchlist
        let label: LocalizedStringResource = failed ? "Retry" : action.title
        Button {
            if failed { retry = UUID() } else { pendingChange = resolved }
        } label: {
            Label { Text(label) } icon: {
                Image(systemName: failed ? "arrow.clockwise" : saved ? "bookmark.fill" : "bookmark")
            }
        }
        .modifier(MacHeroButton(.icon))
        .labelStyle(.iconOnly).help(Text(label))
        .disabled(pendingChange != nil || (!failed && resolved == nil))
        .task(id: Load(root: session.library?.revision, owner: owner.revision, favorite: item.isFavorite, retry: retry)) {
            failed = false
            resolved = nil
            do {
                let result = try await owner.heroWatchlistItem(item)
                try Task.checkCancellation()
                guard session.library?.source(owner.account.id) === owner else { return }
                resolved = result
            } catch { if !Task.isCancelled { failed = true } }
        }
        .task(id: pendingChange != nil) {
            guard let pendingChange else { return }
            defer { self.pendingChange = nil }
            guard !Task.isCancelled, session.library?.source(owner.account.id) === owner else { return }
            do {
                try await owner.toggle(pendingChange, favorite: true)
                guard !Task.isCancelled, session.library?.source(owner.account.id) === owner else { return }
                if session.library !== owner { session.library?.revision = UUID() }
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
                session.failure = .watchlistUpdateFailed
            }
        }
    }
}
#endif
