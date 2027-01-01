#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureHomeCore
import MetadataKit
import SharedRendering
#if canImport(UIKit)
import UIKit
#endif

struct DetailHeroView: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item
            && lhs.backdropItem == rhs.backdropItem
            && lhs.heroHeightFraction == rhs.heroHeightFraction
            && lhs.titleFallbackOverride == rhs.titleFallbackOverride
            && lhs.offersParentNavigation == rhs.offersParentNavigation
            && lhs.presentsEpisodeStill == rhs.presentsEpisodeStill
            && lhs.actionItem == rhs.actionItem
            && (lhs.browserReceded == nil) == (rhs.browserReceded == nil)
            && lhs.scheduleLine == rhs.scheduleLine
            && lhs.spoilerSettings == rhs.spoilerSettings
            && lhs.playTitle == rhs.playTitle
            && lhs.showsPlayPlaceholder == rhs.showsPlayPlaceholder
            && lhs.movieStreamCheck == rhs.movieStreamCheck
            && lhs.movieRelease == rhs.movieRelease
            && lhs.isRetryingPlaybackInventory == rhs.isRetryingPlaybackInventory
            && lhs.allowsDeferredActivation == rhs.allowsDeferredActivation
            && lhs.deferredActionOwner == rhs.deferredActionOwner
            && (lhs.onRetryPlaybackInventory == nil) == (rhs.onRetryPlaybackInventory == nil)
            && lhs.playProgress == rhs.playProgress
            && lhs.playRemainingText == rhs.playRemainingText
            && lhs.playSeasonEpisodeText == rhs.playSeasonEpisodeText
            && lhs.versions == rhs.versions
            && lhs.selectedVersionID == rhs.selectedVersionID
            && lhs.sources == rhs.sources
            && lhs.offlineSourceAccountIDs == rhs.offlineSourceAccountIDs
            && lhs.selectedSourceAccountID == rhs.selectedSourceAccountID
            && lhs.fallbackTechnicalBadges == rhs.fallbackTechnicalBadges
            && lhs.isDiscoveryItem == rhs.isDiscoveryItem
            && lhs.requestCTA == rhs.requestCTA
            && lhs.isRequestingMovie == rhs.isRequestingMovie
            && lhs.requestActingName == rhs.requestActingName
            && lhs.seasonRequestAvailability == rhs.seasonRequestAvailability
            && lhs.seasonRequestAvailabilityResolved == rhs.seasonRequestAvailabilityResolved
            && lhs.seasonRequestAvailabilityFailed == rhs.seasonRequestAvailabilityFailed
            && lhs.isRequestingSeasons == rhs.isRequestingSeasons
            && (lhs.onPlay == nil) == (rhs.onPlay == nil)
            && (lhs.onPlayDisc == nil) == (rhs.onPlayDisc == nil)
            && (lhs.onPlayExternal == nil) == (rhs.onPlayExternal == nil)
            && (lhs.onPlayTrailer == nil) == (rhs.onPlayTrailer == nil)
            && lhs.trailerItem == rhs.trailerItem
            && (lhs.onSelectVersion == nil) == (rhs.onSelectVersion == nil)
            && lhs.loadVersions?.id == rhs.loadVersions?.id
            && (lhs.onSelectSource == nil) == (rhs.onSelectSource == nil)
            && (lhs.onRequest == nil) == (rhs.onRequest == nil)
            && (lhs.onCheckLibrary == nil) == (rhs.onCheckLibrary == nil)
            && (lhs.onRequestSeasons == nil) == (rhs.onRequestSeasons == nil)
            && (lhs.onRetrySeasonRequestAvailability == nil)
                == (rhs.onRetrySeasonRequestAvailability == nil)
            && (lhs.onHeroActionFocused == nil) == (rhs.onHeroActionFocused == nil)
            && (lhs.onHeroActionBlurred == nil) == (rhs.onHeroActionBlurred == nil)
    }

    let item: MediaItem
    @Environment(HeroTrailerController.self) private var heroTrailerController
    @Environment(HeroBackgroundSettingsModel.self) private var heroBackground
    @Environment(\.detailHeaderSettings) private var detailHeaderSettings
    @Environment(\.supplementalRatings) private var supplementalRatings
    @Environment(\.discPlaybackDefault) private var discPlaybackDefault
    @Environment(\.plozzHeroBaseTextScale) private var appTextScale
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.seasonRequestContextID) private var seasonRequestContextID
    @Environment(ProfilesModel.self) private var profiles: ProfilesModel?
    #if os(tvOS)
    @Environment(\.detailEntranceSession) private var detailEntrance
    #endif
    var backdropItem: MediaItem?
    var heroHeightFraction: CGFloat = 1.0
    var titleFallbackOverride: String? = nil
    var offersParentNavigation: Bool = false
    var presentsEpisodeStill: Bool = false
    /// Watched must target the episode Play starts, not the entire series shown in the hero.
    /// Watchlist still targets the show.
    var actionItem: MediaItem?
    var browserReceded: Binding<Bool>?
    var scheduleLine: LocalizedStringResource? = nil
    let spoilerSettings: SpoilerSettings
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    let playTitle: LocalizedStringResource?
    let onPlay: (() -> Void)?
    var onPlayDisc: ((DiscPlaybackBehavior) -> Void)? = nil
    var onPlayExternal: ((ExternalPlayer) -> Void)? = nil
    var showsPlayPlaceholder: Bool = false
    var movieStreamCheck: ItemDetailViewModel.MovieStreamCheck?
    var movieRelease: ExternalTitleAvailability?
    var onRetryPlaybackInventory: (() -> Void)?
    var isRetryingPlaybackInventory = false
    var allowsDeferredActivation = true
    var deferredActionOwner: ObjectIdentifier? = nil
    var playProgress: Double? = nil
    var playRemainingText: String? = nil
    var playSeasonEpisodeText: String? = nil
    var onPlayTrailer: (() -> Void)? = nil
    var trailerItem: MediaItem? = nil
    @State private var trailerFullscreenButtonRequest = 0
    @State private var trailerReturnFocus: HeroRowAction?
    private var trailerButtonLabel: some View {
        TrailerActionButtonLabel(trailer:
            heroTrailerController.isPlaying && heroTrailerController.isReady
                && heroTrailerController.isClaimed(by: .detail, itemID: backdrop.id)
                ? nil : trailerItem
        )
            .frame(width: heroIconSize, height: heroIconSize)
    }
    var versions: [MediaVersion] = []
    var selectedVersionID: String? = nil
    var onSelectVersion: ((String) -> Void)? = nil
    var loadVersions: MediaVersionInventoryLoader? = nil
    var sources: [MediaSourceRef] = []
    var offlineSourceAccountIDs: Set<String> = []
    var selectedSourceAccountID: String? = nil
    var onSelectSource: ((String) -> Void)? = nil
    var fallbackTechnicalBadges: [MediaBadge] = []
    var playButtonFocus: FocusState<Bool>.Binding? = nil
    var onHeroActionFocused: (() -> Void)? = nil
    var onHeroActionBlurred: (() -> Void)? = nil
    var isDiscoveryItem: Bool = false
    var requestCTA: HeroCTA = .play
    var isRequestingMovie: Bool = false
    var requestActingName: String? = nil
    var onRequest: (() -> Void)? = nil
    var onCheckLibrary: (() -> Void)? = nil
    var seasonRequestAvailability: MediaRequestAvailability? = nil
    var seasonRequestAvailabilityResolved: Bool = false
    var seasonRequestAvailabilityFailed: Bool = false
    var isRequestingSeasons: Bool = false
    var onRequestSeasons: (([Int]) -> Void)? = nil
    var onRetrySeasonRequestAvailability: (() -> Void)? = nil

    @FocusState private var playButtonHasFocus: Bool
    @FocusState private var requestPillHasFocus: Bool
    @State private var reservedResumeText: String?
    @FocusState private var refreshButtonHasFocus: Bool

    private enum HeroRowAction: Hashable {
        case play, trailer, watchlist, watched, refresh, more, request, parent
    }

    @FocusState private var heroActionRowFocus: HeroRowAction?

    @Namespace private var heroActionsScope


    @State private var userInitiatedSourceSwitch = false
    @State private var isVersionPickerPresented = false
    @State private var isPresentingSeasonChooser = false
    @State private var isVisible = false
    @State private var pendingPrimaryAction: PendingPrimaryAction?

    private struct PendingPrimaryAction {
        enum Kind { case play, request, seasons }
        let kind: Kind
        let scope: PrimaryActionScope
    }

    private struct PrimaryActionScope: Equatable {
        let owner: ObjectIdentifier?
        let itemID: String
        let accountID: String?
        let profileID: String?
        let requestContext: String
    }

    @State private var heroVisible = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.mediaItemActionHandler) private var actionHandler
    @Environment(\.mediaItemActionContext) private var actionContext
    @Environment(\.mediaItemNavigator) private var navigator
    @State private var refreshPhase: RefreshPhase = .idle
    @State private var breadcrumbAcceptsFocus = false

    private enum RefreshPhase {
        case idle, refreshing, success
    }

    private let heroIconSize: CGFloat = 38

    private let heroGlyphSize: CGFloat = 30

    @Environment(\.colorScheme) private var colorScheme

    @State private var presentationCache = HeroPresentationCache()
    @State private var watchlistRevision = 0

    private var backdrop: MediaItem { backdropItem ?? item }

    private var focusedPresentation: HeroPresentation {
        presentationCache.presentation(for: item)
    }

    private var rootPresentation: HeroPresentation {
        presentationCache.presentation(for: backdrop)
    }

    private var scrimTone: Color { colorScheme == .dark ? .black : .white }

    private var heroLogoBox: CGSize {
        HeroLogoLayout.box(size: detailHeaderSettings?.settings.logoSize ?? .default)
    }

    private var textScale: CGFloat {
        PlozzTypography.scale(local: headerRatingPreferences.textSize.scale, app: appTextScale)
    }

    private var metadataScale: CGFloat {
        PlozzTypography.heroMetadataScale(local: headerRatingPreferences.textSize.scale, app: appTextScale)
    }

    // MARK: - Visible item actions (discoverability)

    private var watchedActionItem: MediaItem { actionItem ?? item }

    private var heroActions: [MediaItemAction] {
        actionHandler?.actions(for: item, context: actionContext) ?? []
    }

    private var watchedActionCandidates: [MediaItemAction] {
        guard actionItem != nil else { return heroActions }
        return actionHandler?.actions(for: watchedActionItem, context: actionContext) ?? []
    }

    private var heroWatchlistAction: MediaItemAction? {
        // Watchlist state lives in the coordinator, so SwiftUI needs this explicit read to
        // invalidate the button when the revision changes.
        _ = watchlistRevision
        let subject = backdrop.watchlistSubject
        let actions = subject.id == item.id
            ? heroActions
            : (actionHandler?.actions(for: subject, context: actionContext) ?? [])
        return actions.first { $0 == .addToWatchlist || $0 == .removeFromWatchlist }
    }

    private var watchlistActionItem: MediaItem { backdrop.watchlistSubject }

    private var heroWatchedAction: MediaItemAction? {
        watchedActionCandidates.first { $0 == .markWatched || $0 == .markUnwatched }
    }

    private var heroMenuActions: [MediaItemAction] {
        var seen = Set<MediaItemAction>()
        return (heroActions
            + (actionHandler?.actions(
                for: backdrop,
                context: actionContext
            ) ?? []))
            .filter { offersHeroAction($0) && seen.insert($0).inserted }
    }

    private func offersHeroAction(_ action: MediaItemAction) -> Bool {
        guard action.isNavigation else { return true }
        if action == .browseFiles { return navigator != nil }
        return offersParentNavigation && !action.navigatesToSelf && navigator != nil
    }

    private var heroContextMenuActions: [MediaItemAction] {
        heroMenuActions.filter { !$0.isPrimaryDetailAction && $0 != heroParentNavigationAction }
    }

    private var heroParentNavigationAction: MediaItemAction? {
        guard offersParentNavigation, navigator != nil else { return nil }
        return (actionHandler?.actions(for: backdrop, context: actionContext) ?? [])
            .first { $0 == .goToSeason }
    }

    @ViewBuilder
    private func scheduleBadge(_ text: LocalizedStringResource) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14 * metadataScale, style: .continuous)
        Text(text)
            .font(.system(size: PlozzTypography.heroSchedule.scaled(by: metadataScale).pointSize, weight: .semibold))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 18 * metadataScale)
            .padding(.vertical, 10 * metadataScale)
            .background {
                if #available(tvOS 26.0, *) {
                    shape.fill(.regularMaterial)
                } else {
                    shape.fill(.ultraThinMaterial)
                }
            }
            .overlay {
                shape.stroke(Color.primary.opacity(0.16), lineWidth: metadataScale)
            }
            .padding(.bottom, 6)
            .contentTransition(.opacity)
            .accessibilityLabel(text)
    }

    @ViewBuilder
    private func parentNavigationButton(action: MediaItemAction) -> some View {
        Button {
            performHeroAction(action)
        } label: {
            Image(systemName: action.systemImage)
                .font(.system(size: heroGlyphSize))
                .foregroundStyle(Color.primary)
                .frame(width: heroIconSize, height: heroIconSize)
        }
        .modifier(HeroActionButtonStyle(prominent: false, circular: true))
        .focused($heroActionRowFocus, equals: .parent)
        .accessibilityLabel(action.title)
    }

    private struct SeriesBreadcrumbButtonStyle: ButtonStyle {
        let isFocused: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(Color.primary)
                .opacity(configuration.isPressed ? 0.7 : (isFocused ? 1 : 0.9))
                .scaleEffect(isFocused && !reduceMotion ? 1.06 : 1, anchor: .leading)
                .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private func seriesBreadcrumb(_ show: String, action: MediaItemAction) -> some View {
        HStack(spacing: 0) {
            Button {
                performHeroAction(action)
            } label: {
                HStack(spacing: 8) {
                    Text(show)
                        .lineLimit(1)
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 24, weight: .semibold))
                }
                .font(.system(size: 30, weight: .semibold))
            }
            .buttonStyle(SeriesBreadcrumbButtonStyle(isFocused: heroActionRowFocus == .parent))
            .disabled(onPlay != nil && !breadcrumbAcceptsFocus)
            .focused($heroActionRowFocus, equals: .parent)
            .accessibilityLabel("Go to \(show)")
            .accessibilityHint(action.title)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        .onChange(
            of: heroActionRowFocus != nil || playButtonHasFocus || playButtonFocus?.wrappedValue == true,
            initial: true
        ) { _, hasFocus in
            if hasFocus { breadcrumbAcceptsFocus = true }
        }
    }

    private var hasHeroActionButtons: Bool {
        heroWatchlistAction != nil || heroWatchedAction != nil
            || heroParentNavigationAction != nil
            || showsMoreMenu
    }

    private var showsRequestPill: Bool {
        guard isDiscoveryItem else { return false }
        switch requestCTA {
        case .request, .requested, .awaitingApproval, .awaitingRelease, .downloading: return true
        case .unavailable: return onCheckLibrary != nil
        case .play: return false
        }
    }
    private func performHeroAction(_ action: MediaItemAction) {
        if action.isNavigation {
            let subject = action == .browseFiles && backdrop.fileBrowserContainerID != nil
                ? backdrop : item
            if let navigator, let target = subject.navigationTarget(for: action) {
                navigator(target)
            }
            return
        }
        let subject: MediaItem
        switch action {
        case .markWatched, .markUnwatched:
            subject = watchedActionItem
        case .addToWatchlist, .removeFromWatchlist:
            subject = watchlistActionItem
        default:
            subject = item
        }
        actionHandler?.perform(action, on: subject, context: actionContext)
    }

    private var featureBadges: [MediaBadge] {
        HeroContentPolicy.fileBadges(versions: versions, selectedID: selectedVersionID, itemBadges: item.technicalBadges)
            ?? fallbackTechnicalBadges
    }

    private var heroRatingBadge: MediaBadge? {
        guard showsContentRatings else { return nil }
        return HeroContentPolicy.ratingBadge(
            focused: focusedPresentation,
            root: rootPresentation
        )
    }

    private var heroRatings: [ExternalRating] {
        headerRatingPreferences.headerRatings(
            from: HeroContentPolicy.ratings(focused: focusedPresentation, root: rootPresentation,
                                            supplemental: supplementalRatings),
            kind: rootPresentation.kind, isAnime: rootPresentation.isAnime,
            hidesRatings: spoilerSettings.shouldHideRatings(for: item)
        )
    }

    private var headerRatingPreferences: DetailPageSettings {
        detailHeaderSettings?.settings ?? .default
    }

    private var heroFamilyGuidanceAge: Double? {
        headerRatingPreferences.headerFamilyGuidanceAge(
            from: HeroContentPolicy.familyGuidanceAge(focused: focusedPresentation, root: rootPresentation),
            hidesRatings: spoilerSettings.shouldHideRatings(for: item)
        )
    }

    private func isYearOnlySubtitle(_ subtitle: String) -> Bool {   // l10n:content — media subtitle from the server
        guard let year = item.productionYear else { return false }
        return subtitle == String(year)
    }

    private var starringCastValues: [String] {
        guard !rootPresentation.isAnime,
              rootPresentation.kind == .movie
                || rootPresentation.kind == .series else {
            return []
        }
        return rootPresentation.starringNames
    }

    private var animeStudioValues: [String] {
        guard rootPresentation.isAnime,
              !rootPresentation.studios.isEmpty else {
            return []
        }
        return rootPresentation.studios
    }

    private var directorValues: [String] {
        guard !rootPresentation.isAnime,
              rootPresentation.kind == .movie else {
            return []
        }
        return rootPresentation.directorNames
    }

    private static let creditColumnWidth: CGFloat = 440
    private var showsCreditColumn: Bool {
        !presentsEpisodeStill
            && (!starringCastValues.isEmpty || !directorValues.isEmpty || !animeStudioValues.isEmpty)
    }

    var body: some View {
        let _ = plozzTraceBodyChanges { Self._printChanges() }
        let hideText = spoilerSettings.shouldHideText(for: item)
        let heroHeight = Self.screenHeight * heroHeightFraction
        let isFullScreenHero = heroHeightFraction >= 1.0
        let baseBottomInset = isFullScreenHero
            ? Self.horizontalSafeAreaInset + PlozzTheme.Metrics.heroLeadingPadding
            : PlozzTheme.Metrics.screenVerticalPadding
        let unshiftedBottomInset = baseBottomInset
            + (browserReceded == nil ? 0 : SeriesEpisodeBrowserLayout.heroContentBottomLift)
        let heroContentDownShift: CGFloat = 90
        let bottomInset = max(
            unshiftedBottomInset - heroContentDownShift,
            min(unshiftedBottomInset, Self.horizontalSafeAreaInset)
        )
        let restingDrop = item.kind == .movie ? bottomInset - baseBottomInset : SeriesEpisodeBrowserLayout.heroContentRestDrop
        let contentLift = DetailHeroContentLiftModifier(
            browserReceded: browserReceded, restingDrop: restingDrop, isMovie: item.kind == .movie
        )
        VStack(alignment: .leading, spacing: 12) {
            if presentsEpisodeStill {
                episodeStill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let scheduleLine {
                scheduleBadge(scheduleLine)
                    .detailEntranceStage(.logo)
            }
            if presentsEpisodeStill {
                titleText(hideText: hideText)
                    .detailEntranceStage(.logo)
            } else {
                HeroLogoArtwork(
                    references: backdrop.artworkReferences(for: .logo),
                    asyncFallbackURL: tmdbLogoFallback,
                    displayedArtworkID: "detail:\(backdrop.stablePresentationID)",
                    maxWidth: heroLogoBox.width,
                    maxHeight: heroLogoBox.height,
                    presentationPolicy: .whenResolved
                ) {
                    titleText(hideText: hideText)
                }
                .padding(.vertical, 16)
                .detailEntranceStage(.logo)
            }
            if let subtitle = item.subtitle,
               !isYearOnlySubtitle(subtitle),
               item.kind != .episode {
                Text(subtitle)
                    .font(.system(size: 26 * metadataScale, weight: .medium))
                    .plozzForeground(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .detailEntranceStage(.metadata)
            }
            let comps = HeroContentPolicy.detailFacts(
                focused: focusedPresentation
            )
            let genreParts = HeroContentPolicy.genres(
                focused: focusedPresentation,
                root: rootPresentation
            )
            let factParts = comps
            let showRatings = !heroRatings.isEmpty || heroFamilyGuidanceAge != nil

            if heroRatingBadge != nil || !genreParts.isEmpty {
                HStack(alignment: .center, spacing: 16 * metadataScale) {
                    if let badge = heroRatingBadge {
                        MediaBadgeChip(badge: badge)
                    }
                    if !genreParts.isEmpty {
                        Text(genreParts.joined(separator: "  ·  "))
                            .font(.system(size: PlozzTypography.heroMetadata.scaled(by: metadataScale).pointSize, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .contentTransition(.opacity)
                    }
                }
                .environment(\.metadataTextScale, metadataScale)
                .frame(maxWidth: .infinity, alignment: .leading)
                .detailEntranceStage(.metadata)
            }
            HeroDescriptionFactsLayout {
                SpoilerSafeOverviewText(
                    overview: HeroContentPolicy.detailDescription(
                        focused: focusedPresentation,
                        root: rootPresentation
                    ),
                    hidesSpoilers: hideText,
                    mode: spoilerSettings.mode,
                    lineCount: PlozzTypography.detailDescriptionLines,
                    fontSize: PlozzTypography.heroDescription.scaled(by: textScale).pointSize,
                    lineSpacing: PlozzTypography.heroDescription.scaled(by: textScale).lineSpacing,
                    maxWidth: .infinity,
                    reservesSpace: false
                )
                .fixedSize(horizontal: false, vertical: true)
                .detailEntranceStage(.metadata)
                ZStack(alignment: .leading) {
                    if !factParts.isEmpty || showRatings || !featureBadges.isEmpty {
                        DetailHeroFactsRow(
                            facts: factParts,
                            ratings: showRatings ? heroRatings : [],
                            familyGuidanceAge: heroFamilyGuidanceAge,
                            featureBadges: featureBadges
                        )
                        .environment(\.metadataTextScale, metadataScale)
                    }
                }
                .heroFactArrivals(ratings: heroRatings, familyGuidanceAge: heroFamilyGuidanceAge, badges: featureBadges)
                .detailEntranceStage(.metadata)
            }
            .padding(.trailing, showsCreditColumn ? Self.creditColumnWidth + 60 : 0)
            let release = movieRelease?.primaryLine()
            if isDiscoveryItem
                ? (showsRequestPill
                    || onPlayTrailer != nil
                    || heroWatchlistAction != nil)
                : ((playTitle != nil && onPlay != nil) || showsPlayPlaceholder || release != nil || onPlayTrailer != nil || hasHeroActionButtons) {
                HStack(spacing: 24) {
                    if isDiscoveryItem {
                        if showsRequestPill { requestPill() }
                        if onPlayTrailer != nil {
                            Button { trailerFullscreenButtonRequest &+= 1 } label: {
                                trailerButtonLabel
                            }
                            .modifier(HeroActionButtonStyle(prominent: !showsRequestPill, circular: true))
                            .prefersDefaultFocus(!showsRequestPill, in: heroActionsScope)
                            .focused($heroActionRowFocus, equals: .trailer)
                            .accessibilityIdentifier("detail-hero-trailer")
                        }
                        if let heroWatchlistAction {
                            watchlistButton(action: heroWatchlistAction)
                        }
                    } else {
                    if (playTitle != nil && onPlay != nil) || showsPlayPlaceholder {
                        playButton(title: playTitle ?? "Play", action: onPlay)
                    } else if let release {
                        movieReleaseLabel(release)
                    }
                    if onPlayTrailer != nil {
                        Button { trailerFullscreenButtonRequest &+= 1 } label: {
                            trailerButtonLabel
                        }
                        .modifier(HeroActionButtonStyle(prominent: false, circular: true))
                        .focused($heroActionRowFocus, equals: .trailer)
                        .accessibilityIdentifier("detail-hero-trailer")
                    }
                    if let heroWatchlistAction {
                        watchlistButton(action: heroWatchlistAction)
                    }
                    if let heroWatchedAction {
                        watchedButton(action: heroWatchedAction)
                    }
                    if !presentsEpisodeStill, let heroParentNavigationAction {
                        parentNavigationButton(action: heroParentNavigationAction)
                    }
                    if showsMoreMenu {
                        moreMenu()
                    }
                    }
                }
                .padding(.top, 8)
                // tvOS enters a focus section only if it intersects the swipe path.
                // Keep the section full width so Up works from far-right season
                // chips.
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusScope(heroActionsScope)
                .focusSection()
                .trailerFullScreenOnMove(
                    controller: heroTrailerController, itemID: backdrop.id, role: .detail,
                    title: item.title,
                    enabled: isVisible && allowsDeferredActivation
                        && heroBackground.settings.detailTrailerEnabled,
                    buttonRequest: trailerFullscreenButtonRequest,
                    onUnavailable: { onPlayTrailer?() },
                    onPresent: { trailerReturnFocus = heroActionRowFocus ?? .play }
                )
                .onChange(of: heroTrailerController.isFullScreen) { _, fullScreen in
                    guard !fullScreen, let returnFocus = trailerReturnFocus else { return }
                    trailerReturnFocus = nil
                    guard isVisible && allowsDeferredActivation else { return }
                    heroActionRowFocus = returnFocus
                    playButtonHasFocus = returnFocus == .play
                    playButtonFocus?.wrappedValue = returnFocus == .play
                }
                // tvOS can scroll the page to reveal each newly focused button,
                // even on horizontal moves within the same row.
                .onChange(of: heroActionRowFocus) { _, focus in
                    if focus != nil {
                        onHeroActionFocused?()
                    } else {
                        onHeroActionBlurred?()
                    }
                }
                .detailEntranceStage(.controls)
            }
        }
        .padding(.top, PlozzTheme.Metrics.screenVerticalPadding)
        .padding(.bottom, bottomInset)
        .padding(.trailing, PlozzTheme.Metrics.screenPadding)
        .padding(.leading, PlozzTheme.Metrics.heroLeadingPadding)
        .frame(maxWidth: .infinity, minHeight: heroHeight, alignment: .bottomLeading)
        .frame(
            height: browserReceded == nil ? nil : heroHeight,
            alignment: .bottomLeading
        )
        .modifier(contentLift)
        .modifier(DetailHeroContentReveal(isVisible: heroVisible || hasStagedEntrance, reduceMotion: reduceMotion))
        .background(alignment: .bottom) {
            if !presentsEpisodeStill {
                heroBackdrop()
                    .heroArtworkSource(id: "detail:\(backdrop.stablePresentationID)")
                    .id(backdrop.id)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if showsCreditColumn {
                VStack(alignment: .leading, spacing: 8 * metadataScale) {
                    if !animeStudioValues.isEmpty {
                        DetailHeroCreditLine(
                            label: "Studio",
                            values: animeStudioValues
                        )
                    } else if !starringCastValues.isEmpty {
                        DetailHeroCreditLine(
                            label: "Starring",
                            values: starringCastValues
                        )
                    }
                    if !directorValues.isEmpty {
                        DetailHeroCreditLine(
                            label: "Director",
                            values: directorValues
                        )
                    }
                    if let sourceMaterial = rootPresentation.sourceMaterial {
                        DetailHeroCreditLine(
                            label: "Based on",
                            values: [sourceMaterial]
                        )
                    }
                }
                .font(.system(size: PlozzTypography.heroCredit.scaled(by: metadataScale).pointSize, weight: .semibold))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: Self.creditColumnWidth, alignment: .trailing)
                .shadow(color: .black.opacity(colorScheme == .light ? 0.22 : 0.55), radius: 5, y: 1)
                .padding(.trailing, PlozzTheme.Metrics.screenPadding)
                .padding(.bottom, bottomInset)
                .contentTransition(.opacity)
                .allowsHitTesting(false)
                .modifier(contentLift)
                .modifier(DetailHeroContentReveal(isVisible: heroVisible || hasStagedEntrance, reduceMotion: reduceMotion))
                .detailEntranceStage(.metadata)
            }
        }
        .contextMenu {
            heroContextMenu
        }
        .plozzSheet(isPresented: $isVersionPickerPresented) {
            MediaVersionPicker(versions: versions, selectedVersionID: selectedVersionID, loadVersions: loadVersions) {
                cancelPendingPrimaryAction()
                onSelectVersion?($0)
            }
        }
        .confirmationDialog("Request Seasons", isPresented: $isPresentingSeasonChooser, titleVisibility: .visible) {
            if let seasonRequestAvailability {
                SeasonRequestMenuContent(
                    availability: seasonRequestAvailability,
                    requestAllTitle: "Request All Seasons",
                    isSubmitting: isRequestingSeasons,
                    refreshFailed: seasonRequestAvailabilityFailed,
                    onRefresh: onRetrySeasonRequestAvailability,
                    onRequest: { seasons in
                        isPresentingSeasonChooser = false
                        onRequestSeasons?(seasons)
                    }
                )
            }
            Button("Cancel", role: .cancel) { isPresentingSeasonChooser = false }
        }
        .overlay(alignment: .top) {
            TrailerPlaybackCue(heroFocused:
                isVisible && heroBackground.settings.detailTrailerEnabled
                    && heroTrailerController.isPlaying
                    && heroTrailerController.isClaimed(by: .detail, itemID: backdrop.id)
                    && (heroActionRowFocus != nil || playButtonHasFocus || playButtonFocus?.wrappedValue == true),
                isReceded: browserReceded ?? .constant(false)
            )
            .padding(.top, 40)
        }
        .onAppear {
            isVisible = true
            guard !heroVisible else { return }
            heroVisible = true
        }
        .onDisappear {
            isVisible = false
            cancelPendingPrimaryAction()
        }
        .onChange(of: primaryActionScope) { _, _ in cancelPendingPrimaryAction() }
        .onChange(of: canActivateDeferredAction) { _, allowed in
            if !allowed { cancelPendingPrimaryAction() }
        }
        .onChange(of: onPlay != nil) { _, _ in activatePendingPrimaryAction() }
        .onChange(of: onRequest != nil) { _, _ in activatePendingPrimaryAction() }
        .onChange(of: showsPlayPlaceholder) { _, _ in activatePendingPrimaryAction() }
        .onChange(of: isRetryingPlaybackInventory) { _, _ in activatePendingPrimaryAction() }
        .onChange(of: seasonRequestAvailability) { _, _ in activatePendingPrimaryAction() }
        .onChange(of: seasonRequestAvailabilityResolved) { _, _ in activatePendingPrimaryAction() }
        .onChange(of: seasonRequestAvailabilityFailed) { _, _ in activatePendingPrimaryAction() }
        #if os(tvOS)
        .onChange(of: detailEntrance?.primaryActionPressGeneration) { _, _ in
            if playButtonHasFocus || playButtonFocus?.wrappedValue == true || heroActionRowFocus == .play {
                queuePrimaryAction(.play)
            } else if heroActionRowFocus == .request {
                if item.kind == .series, onRequestSeasons != nil {
                    queuePrimaryAction(.seasons)
                } else if onRequest != nil {
                    queuePrimaryAction(.request)
                }
            }
        }
        .onChange(of: detailEntrance?.blocksNavigation) { _, _ in activatePendingPrimaryAction() }
        #endif
        .onReceive(
            NotificationCenter.default.publisher(
                for: .watchlistIntentDidChange
            )
        ) { _ in
            watchlistRevision &+= 1
        }
        .animation(.easeInOut(duration: 0.2), value: item.id)
        .animation(.easeInOut(duration: 0.3), value: backdrop.id)
        // Late server discovery also changes the selected account. Only a user-initiated
        // switch should move focus back to the menu.
        .onChange(of: selectedSourceAccountID) { _, _ in
            guard userInitiatedSourceSwitch else { return }
            userInitiatedSourceSwitch = false
            if showsMoreMenu { heroActionRowFocus = .more }
        }

    }

    private func movieReleaseLabel(_ title: LocalizedStringResource) -> some View {
        let today = Calendar.current.startOfDay(for: Date())
        let dated = movieRelease?.releaseEvents.contains { $0.date >= today } == true
        return HStack(spacing: 12) {
            if dated { Image(systemName: "calendar").accessibilityHidden(true) }
            Text(title)
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(Color.primary.opacity(0.8))
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .padding(.horizontal, 28)
        .frame(minHeight: 68)
        .background(Color.primary.opacity(0.09), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.11)))
        .accessibilityIdentifier("detail-movie-release")
    }

    private var primaryActionScope: PrimaryActionScope {
        let root = backdropItem ?? item
        return PrimaryActionScope(
            owner: deferredActionOwner, itemID: root.id,
            accountID: selectedSourceAccountID ?? root.sourceAccountID,
            profileID: profiles?.activeProfile.id, requestContext: seasonRequestContextID
        )
    }

    private var canActivateDeferredAction: Bool {
        #if os(tvOS)
        isVisible && allowsDeferredActivation && scenePhase == .active && detailEntrance?.isClosing != true
        #else
        isVisible && allowsDeferredActivation && scenePhase == .active
        #endif
    }

    private func queuePrimaryAction(_ kind: PendingPrimaryAction.Kind) {
        guard canActivateDeferredAction, pendingPrimaryAction == nil else { return }
        pendingPrimaryAction = PendingPrimaryAction(kind: kind, scope: primaryActionScope)
        activatePendingPrimaryAction()
    }

    private func cancelPendingPrimaryAction() {
        pendingPrimaryAction = nil
        isPresentingSeasonChooser = false
    }

    private func preparePrimaryAction() {
        if pendingPrimaryAction != nil { pendingPrimaryAction = nil }
        #if os(tvOS)
        detailEntrance?.finishOpeningForPrimaryAction()
        #endif
    }

    private func activatePendingPrimaryAction() {
        guard let pending = pendingPrimaryAction else { return }
        guard canActivateDeferredAction, pending.scope == primaryActionScope else {
            cancelPendingPrimaryAction()
            return
        }
        switch pending.kind {
        case .play:
            guard movieStreamCheck == nil else { cancelPendingPrimaryAction(); return }
            if let onRetryPlaybackInventory, !isRetryingPlaybackInventory {
                preparePrimaryAction()
                onRetryPlaybackInventory()
            } else if let onPlay, !isRetryingPlaybackInventory {
                preparePrimaryAction()
                heroTrailerController.stop()
                onPlay()
            } else if !showsPlayPlaceholder {
                pendingPrimaryAction = nil
            }
        case .request:
            preparePrimaryAction()
            if requestCTA == .request { onRequest?() }
        case .seasons:
            if let seasonRequestAvailability, !seasonRequestAvailability.seasons.isEmpty,
               onRequestSeasons != nil {
                preparePrimaryAction()
                isPresentingSeasonChooser = true
            } else if seasonRequestAvailabilityFailed || seasonRequestAvailabilityResolved {
                pendingPrimaryAction = nil
            }
        }
    }

    private var hasStagedEntrance: Bool {
        #if os(tvOS)
        detailEntrance != nil
        #else
        false
        #endif
    }

    @ViewBuilder
    private func episodeStill() -> some View {
        let width = Self.screenWidth * 0.40
        let source = EpisodeArtworkSource(
            item: item, spoilerSettings: spoilerSettings, policy: artworkPolicy.forArea(.episodes)
        )
        FallbackAsyncImage(
            references: source.references,
            variant: .landscapeCard,
            artworkPolicy: source.policy,
            asyncFallbackURL: source.fallbackURL,
            pinIdentity: source.pinIdentity
        ) {
            MediaArtworkPlaceholder(
                symbol: .init(for: item), cornerRadius: PlozzMetrics.standard.landscapeCardCornerRadius
            )
        }
        .blur(radius: source.treatment == .blurred ? 28 : 0)
        .frame(width: width, height: width * 9 / 16)
        .clipShape(
            RoundedRectangle(
                cornerRadius: PlozzMetrics.standard.landscapeCardCornerRadius,
                style: .continuous
            )
        )
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
        .id(item.id)
        .transition(.opacity)
        .accessibilityHidden(true)
    }

    private func heroBackdrop() -> some View {
        let ladder = artworkPolicy.forArea(.details).references(for: backdrop, placement: .detailBackdrop)
        HeroArtDiagnostics.emitOnce(
            stage: "detail-draw",
            key: backdrop.id
        ) {
            "DETAIL \(backdrop.title) draws=\(HeroArtDiagnostics.brief(ladder.first)) "
            + "ladder=[\(ladder.map(HeroArtDiagnostics.brief).joined(separator: " , "))] "
            + "selections=\(backdrop.artworkSelections.map(\.placement.rawValue).joined(separator: ",")) "
            + "legacyHero=\(HeroArtDiagnostics.brief(backdrop.heroBackdropURL)) "
            + "legacyBackdrop=\(HeroArtDiagnostics.brief(backdrop.backdropURL))"
        }
        return SeriesDetailHeroBackdrop(
            references: ladder,
            asyncFallbackURL: tmdbBackdropFallback,
            itemID: backdrop.id,
            artworkIdentity: backdrop.stablePresentationID,
            lookupIdentity: MetadataQuery(backdrop).seriesScoped.enrichmentCacheKey,
            width: Self.screenWidth,
            height: Self.screenHeight * heroHeightFraction,
            scrimTone: scrimTone,
            receded: browserReceded ?? .constant(false),
            isMovie: item.kind == .movie,
            trailerController: heroTrailerController,
            showsTrailer: heroBackground.settings.detailTrailerEnabled
                && heroTrailerController.isShowing((backdropItem ?? item).id)
                && heroTrailerController.isPlaying
        )
        .environment(
            \.heroScrimHeightScale,
            PlozzTypography.heroScrimScale(
                textScale: textScale, logoSize: headerRatingPreferences.logoSize,
                lines: PlozzTypography.detailDescriptionLines
            )
        )
    }

    @ViewBuilder
    private func playButton(title: LocalizedStringResource, action: (() -> Void)?) -> some View {
        let target = (actionItem ?? item).selectingVersion(selectedVersionID)
        let opensMenu = target.effectiveDiscPlayback(default: discPlaybackDefault) == .openMenu
        let liveResumeText = opensMenu ? nil : resumeText
        let sizingText = reservedResumeText ?? liveResumeText
        let button = Button {
            guard movieStreamCheck != .checking, !isRetryingPlaybackInventory, pendingPrimaryAction == nil else { return }
            if let onRetryPlaybackInventory {
                preparePrimaryAction()
                onRetryPlaybackInventory()
            } else if let action {
                preparePrimaryAction()
                heroTrailerController.stop()
                action()
            } else if showsPlayPlaceholder {
                queuePrimaryAction(.play)
            }
        } label: {
            ZStack {
                if let sizingText, !opensMenu, onRetryPlaybackInventory == nil {
                    playResumeSizer(remaining: sizingText).hidden()
                }
                if movieStreamCheck == .failed {
                    Label("Try Again", systemImage: "arrow.clockwise")
                } else if onRetryPlaybackInventory != nil {
                    NoStreamsButtonLabel(
                        isLoading: isRetryingPlaybackInventory,
                        onLight: playButtonHasFocus || colorScheme == .light
                    )
                } else {
                    PlayResumeButtonLabel(
                        title: opensMenu ? "Open disc menu" : title,
                        progress: opensMenu ? nil : playProgress,
                        remainingText: opensMenu ? nil : playRemainingText,
                        seasonEpisodeText: opensMenu ? nil : playSeasonEpisodeText,
                        onLight: playButtonHasFocus || colorScheme == .light,
                        isPlaceholder: action == nil,
                        isLoading: pendingPrimaryAction?.kind == .play,
                        separatesEpisodeText: target.startsWatching,
                        systemImage: opensMenu ? "opticaldisc" : (versions.first(where: { $0.id == selectedVersionID })
                            ?? (versions.allSatisfy(\.isExternalSource) ? versions.first : nil))?.isExternalSource == true
                            ? "arrow.up.forward.app" : "play.fill"
                    )
                }
            }
        }
        .modifier(HeroActionButtonStyle(prominent: true))
        .focused($playButtonHasFocus)
        .focused($heroActionRowFocus, equals: .play)
        .accessibilityIdentifier("detail-hero-play")
        .contextMenu {
            DetailPlayAlternatives(target: { target }, onPlayDisc: onPlayDisc, onPlayExternal: onPlayExternal) {
                preparePrimaryAction()
                heroTrailerController.stop()
            }
            heroContextMenu
        }
        .accessibilityValue(pendingPrimaryAction?.kind == .play ? Text("Loading") : Text(verbatim: ""))
        .onChange(of: liveResumeText) { _, new in
            if let new { reservedResumeText = new }
        }
        .onAppear {
            if let liveResumeText { reservedResumeText = liveResumeText }
        }

        if let playButtonFocus {
            button
                .focused(playButtonFocus, equals: true)
                .prefersDefaultFocus(true, in: heroActionsScope)
        } else {
            button
                .prefersDefaultFocus(true, in: heroActionsScope)
        }
    }

    @ViewBuilder
    private func requestPill() -> some View {
        if item.kind == .series {
            seriesRequestPill()
        } else {
            titleRequestPill()
        }
    }

    private func seriesRequestPill() -> some View {
        let availability = seasonRequestAvailability.flatMap { $0.seasons.isEmpty ? nil : $0 }
        let presentation = availability.map {
            SeasonRequestPresentation(availability: $0, isSubmitting: isRequestingSeasons)
        }
        let title: LocalizedStringResource = presentation?.title
            ?? (seasonRequestAvailabilityFailed ? "Retry Seasons" : SeasonRequestHeroPresentation.inactiveTitle(
                availabilityLoaded: seasonRequestAvailability != nil,
                resolved: seasonRequestAvailabilityResolved
            ))
        let symbol = presentation?.systemImage
            ?? (seasonRequestAvailabilityFailed ? "arrow.clockwise"
                : (seasonRequestAvailabilityResolved ? "exclamationmark.circle" : "clock"))
        return Button {
            guard pendingPrimaryAction == nil else { return }
            if availability != nil {
                preparePrimaryAction()
                isPresentingSeasonChooser = true
            } else if seasonRequestAvailabilityFailed {
                preparePrimaryAction()
                onRetrySeasonRequestAvailability?()
            } else if !seasonRequestAvailabilityResolved, onRequestSeasons != nil {
                queuePrimaryAction(.seasons)
            }
        } label: {
            Label {
                Text(title)
            } icon: {
                ActionProgressIcon(
                    systemName: symbol, isLoading: pendingPrimaryAction?.kind == .seasons,
                    onLight: requestPillHasFocus || colorScheme == .light
                )
            }
        }
        .modifier(HeroActionButtonStyle(
            prominent: availability?.requestableMissingSeasonNumbers.isEmpty == false || seasonRequestAvailabilityFailed
        ))
        .prefersDefaultFocus(true, in: heroActionsScope)
        .focused($requestPillHasFocus)
        .focused($heroActionRowFocus, equals: .request)
        .disabled(
            (availability != nil && onRequestSeasons == nil)
                || (seasonRequestAvailabilityFailed && onRetrySeasonRequestAvailability == nil)
        )
        .accessibilityIdentifier("detail-hero-request")
        .accessibilityLabel(requestActingName.map { Text("\(Text(title)) as \($0)") } ?? Text(title))
        .accessibilityValue(pendingPrimaryAction?.kind == .seasons
            ? Text("Loading") : (presentation?.detail.map { Text($0) } ?? Text(verbatim: "")))
        .accessibilityHint("View season statuses or request missing seasons")
    }

    @ViewBuilder
    private func titleRequestPill() -> some View {
        switch requestCTA {
        case .request:
            let label = requestActingName.map { "Request as \($0)" } ?? "Request"
            let loading = isRequestingMovie || pendingPrimaryAction?.kind == .request
            Button {
                guard !isRequestingMovie, pendingPrimaryAction == nil else { return }
                preparePrimaryAction()
                onRequest?()
            } label: {
                Label {
                    Text(label)
                } icon: {
                    ActionProgressIcon(
                        systemName: "plus.circle", isLoading: loading,
                        onLight: heroActionRowFocus == .request || colorScheme == .light
                    )
                }
            }
            .modifier(HeroActionButtonStyle(prominent: true))
            .prefersDefaultFocus(true, in: heroActionsScope)
            .focused($heroActionRowFocus, equals: .request)
            .accessibilityLabel(label)
            .accessibilityValue(loading ? Text("Loading") : Text(verbatim: ""))
        case let .downloading(progress):
            let percent = Int((progress * 100).rounded())
            Button {} label: {
                HStack(spacing: 16) {
                    Image(systemName: "arrow.down.circle")
                    ResumeProgressCapsule(progress: progress, onLight: requestPillHasFocus || colorScheme == .light, floorsMinimumFill: false)
                    Text("\(percent)%").lineLimit(1)
                }
            }
            .modifier(HeroActionButtonStyle(prominent: false))
            .focused($requestPillHasFocus)
            .prefersDefaultFocus(true, in: heroActionsScope)
            .focused($heroActionRowFocus, equals: .request)
            .accessibilityLabel("Downloading \(percent) percent")
        case .requested, .awaitingApproval, .awaitingRelease:
            Button {} label: {
                Label(requestCTA.requestStatusTitle, systemImage: requestCTA.requestStatusSystemImage)
            }
            .modifier(HeroActionButtonStyle(prominent: false))
            .prefersDefaultFocus(true, in: heroActionsScope)
            .focused($heroActionRowFocus, equals: .request)
            .accessibilityLabel(Text(requestCTA.requestStatusTitle))
        case .unavailable:
            if let onCheckLibrary {
                Button("Check again", systemImage: "arrow.clockwise", action: onCheckLibrary)
                    .modifier(HeroActionButtonStyle(prominent: false))
                    .prefersDefaultFocus(true, in: heroActionsScope)
                    .focused($heroActionRowFocus, equals: .request)
            }
        case .play:
            EmptyView()
        }
    }

    private var resumeText: String? {
        guard let playRemainingText, let playProgress, playProgress > 0, playProgress < 1 else { return nil }
        return playSeasonEpisodeText.map { "\($0) • \(playRemainingText)" } ?? playRemainingText
    }

    private func playResumeSizer(remaining: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: "play.fill")
            ResumeProgressCapsule(progress: 1, onLight: playButtonHasFocus || colorScheme == .light, width: 75)
            Text(remaining)
                .lineLimit(1)
        }
    }

    private var serverChoices: [MediaSourceRef] {
        var seen = Set<String>()
        var result: [MediaSourceRef] = []
        for source in sources where seen.insert(source.accountID).inserted {
            result.append(source)
        }
        return result
    }

    private var showsMoreMenu: Bool {
        (serverChoices.count > 1 && onSelectSource != nil)
            || (versions.count > 1 && onSelectVersion != nil)
            || !moreMenuActions.isEmpty
    }

    private var moreMenuActions: [MediaItemAction] {
        heroMenuActions.filter { $0 == .browseFiles } + heroMenuActions.filter { $0 == .dropShow || $0 == .undropShow }
    }

    @ViewBuilder
    private func moreMenu() -> some View {
        PlaybackSourceMenuButton(
            sources: serverChoices,
            selectedSourceID: selectedSourceAccountID,
            offlineSourceAccountIDs: offlineSourceAccountIDs,
            versions: versions,
            selectedVersionID: selectedVersionID,
            loadVersions: loadVersions,
            actions: moreMenuActions.map {
                PlaybackSourceMenuAction(id: $0.rawValue, title: $0.title, systemImage: $0.systemImage)
            },
            onSelectSource: { accountID in
                cancelPendingPrimaryAction()
                userInitiatedSourceSwitch = true
                onSelectSource?(accountID)
            },
            onSelectVersion: { versionID in
                cancelPendingPrimaryAction()
                onSelectVersion?(versionID)
            },
            onPerformAction: { id in
                guard let action = moreMenuActions.first(where: { $0.rawValue == id }) else { return }
                if action == .browseFiles {
                    performHeroAction(.browseFiles)
                } else {
                    performHeroMenuAction(action)
                }
            },
            onDismiss: {
                heroActionRowFocus = .more
            }
        ) {
            Image(systemName: "ellipsis")
                .font(.system(size: heroGlyphSize))
                .foregroundStyle(Color.primary)
                .frame(width: heroIconSize, height: heroIconSize)
        }
        .modifier(HeroActionButtonStyle(prominent: false, circular: true))
        .focused($heroActionRowFocus, equals: .more)
        .accessibilityIdentifier("detail-hero-more")
        .accessibilityLabel("More actions")
    }

    @ViewBuilder
    private var heroContextMenu: some View {
        ForEach(heroContextMenuActions) { action in
            Button(action.title, systemImage: action.systemImage) {
                performHeroMenuAction(action)
            }
        }
        if serverChoices.count > 1, let onSelectSource {
            let currentServer = serverChoices.first {
                $0.accountID == selectedSourceAccountID
            } ?? serverChoices.first
            if let currentServer {
                Picker(
                    selection: Binding(
                        get: { currentServer.accountID },
                        set: { accountID in
                            cancelPendingPrimaryAction()
                            userInitiatedSourceSwitch = true
                            onSelectSource(accountID)
                        }
                    )
                ) {
                    ForEach(serverChoices) { source in
                        Text(source.displayName)
                            .tag(source.accountID)
                    }
                } label: {
                    Label(currentServer.displayName, systemImage: "server.rack")
                }
                .pickerStyle(.menu)
            }
        }
        if versions.count > 1, onSelectVersion != nil {
            Button("Version", systemImage: "film.stack") {
                cancelPendingPrimaryAction()
                isVersionPickerPresented = true
            }
        }
    }

    private func performHeroMenuAction(_ action: MediaItemAction) {
        guard !action.isNavigation else {
            performHeroAction(action)
            return
        }
        let target: MediaItem
        if action == .addToWatchlist || action == .removeFromWatchlist {
            target = backdrop
        } else {
            target = item
        }
        actionHandler?.perform(action, on: target, context: actionContext)
    }

    @ViewBuilder
    private func watchlistButton(action: MediaItemAction) -> some View {
        let isWatchlisted = action == .removeFromWatchlist
        Button { performHeroAction(action) } label: {
            Image(systemName: isWatchlisted ? "bookmark.fill" : "bookmark")
                .font(.system(size: heroGlyphSize))
                .foregroundStyle(isWatchlisted ? Color.accentColor : Color.primary)
                .contentTransition(.opacity)
                .symbolEffect(.bounce, value: isWatchlisted)
                .frame(width: heroIconSize, height: heroIconSize)
        }
        .modifier(HeroActionButtonStyle(prominent: false, circular: true))
        .animation(.easeInOut(duration: 0.2), value: isWatchlisted)
        .focused($heroActionRowFocus, equals: .watchlist)
        .accessibilityIdentifier("detail-hero-watchlist")
        .accessibilityLabel(action.title)
        .accessibilityValue(
            isWatchlisted ? "In Watchlist" : "Not in Watchlist"
        )
    }

    @ViewBuilder
    private func watchedButton(action: MediaItemAction) -> some View {
        Button { performHeroAction(action) } label: {
            ZStack {
                Image(systemName: "eye")
                    .font(.system(size: heroGlyphSize))
                    .foregroundStyle(Color.primary)
                    .opacity(watchedActionItem.isPlayed ? 0 : 1)
                    .scaleEffect(watchedActionItem.isPlayed ? 0.4 : 1)

                ZStack {
                    Circle()
                        .fill(ThemePalette.brandBlue)
                    // The surrounding animation suppresses subtree animations
                    // when `isPlayed` is unchanged, so draw the check in the
                    // same transaction as the state change.
                    CheckmarkShape(progress: watchedActionItem.isPlayed ? 1 : 0)
                        .stroke(Color.white,
                                style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                        .padding(heroIconSize * 0.20)
                        .animation(.easeOut(duration: 0.32).delay(0.24), value: watchedActionItem.isPlayed)
                }
                .opacity(watchedActionItem.isPlayed ? 1 : 0)
                .scaleEffect(watchedActionItem.isPlayed ? 1 : 0.4)
            }
            .frame(width: heroIconSize, height: heroIconSize)
            .animation(.easeOut(duration: 0.18), value: watchedActionItem.isPlayed)
        }
        .modifier(HeroActionButtonStyle(prominent: false, circular: true))
        .focused($heroActionRowFocus, equals: .watched)
        .accessibilityIdentifier("detail-hero-watched")
        .accessibilityLabel(action.title)
        .accessibilityValue(watchedActionItem.isPlayed ? "Watched" : "Not watched")
    }

    private func titleText(hideText: Bool) -> some View {
        let resolvedTitle = seriesContextTitle == nil
            ? HeroPresentation.normalizedTitle(for: item)
            : item.title
        let title: Text
        if let override = titleFallbackOverride {
            title = Text(verbatim: override)
        } else if hideText {
            title = Text(spoilerSettings.maskedTitle(for: item))
        } else {
            title = Text(verbatim: resolvedTitle)
        }
        return VStack(alignment: .leading, spacing: 4) {
            if let show = seriesContextTitle {
                if let action = heroParentNavigationAction {
                    seriesBreadcrumb(show, action: action)
                } else {
                    Text(show)
                        .font(.system(size: 30 * metadataScale, weight: .semibold))
                        .plozzForeground(.secondary)
                        .lineLimit(1)
                }
            }
            title
                .font(.system(size: PlozzTypography.heroFallbackTitle.scaled(by: textScale).pointSize, weight: .bold))
                .lineLimit(2)
                .minimumScaleFactor(0.5)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: HeroDescriptionFactsLayout.maximumWidth, alignment: .leading)
                .contentTransition(.opacity)
        }
    }

    private var seriesContextTitle: String? {
        guard titleFallbackOverride == nil, item.kind == .episode else { return nil }
        return item.parentTitle
    }

    private static var screenHeight: CGFloat {
        #if canImport(UIKit)
        return UIScreen.main.bounds.height
        #else
        return 1080
        #endif
    }

    private static var screenWidth: CGFloat {
        #if canImport(UIKit)
        return UIScreen.main.bounds.width
        #else
        return 1920
        #endif
    }

    private static var horizontalSafeAreaInset: CGFloat {
        #if canImport(UIKit)
        let inset = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .safeAreaInsets.left
        return inset ?? 90
        #else
        return 90
        #endif
    }

    private var tmdbBackdropFallback: (@Sendable () async -> URL?)? {
        MediaArtworkSource.heroFallback(for: backdrop, placement: .detailBackdrop, language: artworkPolicy.artworkLanguage)
    }

    private var tmdbLogoFallback: HeroLogoFallback? {
        let source = backdrop
        switch source.kind {
        case .mixedLibrary, .folder, .collection, .unknown:
            return nil
        default:
            break
        }
        return HeroLogoFallback(for: source, localizedResolve: { language in
            await ArtworkRouter.shared.artworkURL(.logo, for: source, language: language)
        })
    }

}

// Building both MediaItem-backed actions inline in the nested Play button exhausts the Apple TV
// main-thread stack.
private struct DetailPlayAlternatives: View {
    let target: () -> MediaItem
    let onPlayDisc: ((DiscPlaybackBehavior) -> Void)?
    let onPlayExternal: ((ExternalPlayer) -> Void)?
    let preparePlayback: () -> Void

    var body: some View {
        if let onPlayDisc {
            DiscPlaybackAlternativeAction(item: target()) { selection in
                guard let behavior = selection.discPlaybackOverride else { return }
                preparePlayback()
                onPlayDisc(behavior)
            }
        }
        if let onPlayExternal {
            ExternalPlaybackActions(item: target()) { player in
                preparePlayback()
                onPlayExternal(player)
            }
        }
    }
}

private struct CheckmarkShape: Shape {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard progress > 0 else { return path }

        let w = rect.width, h = rect.height
        let start = CGPoint(x: w * 0.26, y: h * 0.52)
        let mid   = CGPoint(x: w * 0.44, y: h * 0.70)
        let end   = CGPoint(x: w * 0.74, y: h * 0.24)

        let firstLen = hypot(mid.x - start.x, mid.y - start.y)
        let secondLen = hypot(end.x - mid.x, end.y - mid.y)
        let total = firstLen + secondLen
        let drawn = min(1, progress) * total

        path.move(to: start)
        if drawn <= firstLen {
            let t = firstLen == 0 ? 0 : drawn / firstLen
            path.addLine(to: CGPoint(x: start.x + t * (mid.x - start.x),
                                     y: start.y + t * (mid.y - start.y)))
        } else {
            path.addLine(to: mid)
            let t = secondLen == 0 ? 0 : (drawn - firstLen) / secondLen
            path.addLine(to: CGPoint(x: mid.x + t * (end.x - mid.x),
                                     y: mid.y + t * (end.y - mid.y)))
        }
        return path
    }
}

private struct DetailHeroCreditLine: View {
    let label: LocalizedStringResource
    let values: [String]
    @Environment(\.themePalette) private var palette

    var body: some View {
        let capped = Array(values.prefix(3))
        return text(capped)
    }

    private func text(_ values: [String]) -> some View {
        (
            Text(label).foregroundStyle(palette.tertiaryText)
            + Text(verbatim: " ")
            + Text(verbatim: values.formatted())
                .foregroundStyle(palette.primaryText)
        )
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct DetailHeroFactsRow: View {
    let facts: [String]
    let ratings: [ExternalRating]
    let familyGuidanceAge: Double?
    let featureBadges: [MediaBadge]
    @Environment(\.metadataTextScale) private var textScale

    var body: some View {
        WrappingHStackLayout(
            alignment: .leading,
            spacing: 16 * textScale,
            lineSpacing: 8 * textScale
        ) {
            if !facts.isEmpty {
                Text(facts.joined(separator: "  ·  "))
                    .font(.system(size: PlozzTypography.heroMetadata.scaled(by: textScale).pointSize, weight: .medium))
                    .plozzForeground(.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .contentTransition(.opacity)
            }
            if let familyGuidanceAge {
                FamilyGuidanceAgeBadge(age: familyGuidanceAge).heroFactArrival(HeroFactID.familyGuidance)
            }
            ForEach(ratings) { rating in
                RatingBadge(rating: rating).heroFactArrival(rating.id)
            }
            ForEach(featureBadges) { badge in
                MediaBadgeChip(badge: badge).heroFactArrival(badge.id)
            }
        }
        .frame(maxWidth: 1200, alignment: .leading)
    }
}

final class HeroPresentationCache {
    private var entries: [String: (item: MediaItem, presentation: HeroPresentation)] = [:]

    func presentation(for item: MediaItem) -> HeroPresentation {
        if let cached = entries[item.id], cached.item == item { return cached.presentation }
        let built = HeroPresentation(
            item: item,
            artworkStyle: .landscape,
            surface: .detail
        )
        if entries.count > 8 { entries.removeAll(keepingCapacity: true) }
        entries[item.id] = (item, built)
        return built
    }
}

private struct DetailHeroContentLiftModifier: ViewModifier {
    @Binding var receded: Bool
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV
    let isMovie: Bool
    let restingDrop: CGFloat
    let returnFade: Animation

    init(browserReceded: Binding<Bool>?, restingDrop: CGFloat, isMovie: Bool) {
        self.isMovie = isMovie
        _receded = browserReceded ?? .constant(false)
        self.restingDrop = browserReceded == nil ? 0 : restingDrop
        returnFade = isMovie ? SeriesHeroRevealTransition.movieContentReturn : SeriesHeroRevealTransition.ambient
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let pageMoves = legacyTV && isMovie
        content
            .geometryGroup()
            .offset(y: heroOffset(receded: receded))
            .transaction(value: receded) { if pageMoves { $0.animation = nil } }
            // UIKit won't focus a zero-alpha view, so mask the hero to keep Up working
            // from the season bar. Extend the mask to fit the focus halo.
            .mask {
                Rectangle()
                    .padding(-600)
                    .opacity(receded ? 0 : 1)
                    .animation(
                        reduceMotion ? nil : (receded ? SeriesHeroRevealTransition.heroContentFadeExit : returnFade),
                        value: receded
                    )
            }
    }

    private func heroOffset(receded: Bool) -> CGFloat {
        if legacyTV && isMovie && receded { return restingDrop - SeriesEpisodeBrowserLayout.movieTravel }
        return receded
            ? -SeriesEpisodeBrowserLayout.heroContentRecedeLift
            : restingDrop
    }
}

private struct SeriesDetailHeroBackdrop: View {
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV
    let references: [ArtworkReference]
    let asyncFallbackURL: (@Sendable () async -> URL?)?
    let itemID: String
    let artworkIdentity: String
    let lookupIdentity: String
    let width: CGFloat
    let height: CGFloat
    let scrimTone: Color
    @Binding var receded: Bool
    let isMovie: Bool
    let trailerController: HeroTrailerController
    let showsTrailer: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(tvOS)
    @Environment(\.detailEntranceSession) private var detailEntrance
    #endif

    var body: some View {
        let pageMoves = legacyTV && isMovie
        let lift = pageMoves ? SeriesEpisodeBrowserLayout.movieTravel : SeriesEpisodeBrowserLayout.heroBackdropRecedeLift
        HeroBackdropLayer(
            references: references,
            asyncFallbackURL: asyncFallbackURL,
            height: height,
            scrimTone: scrimTone,
            verticalOffset: 0,
            ignoresOverscan: false,
            stillImageOpacity: showsTrailer ? 0 : 1,
            pinIdentity: "detail:\(artworkIdentity)",
            lookupIdentity: lookupIdentity
        ) {
            if showsTrailer {
                ZStack {
                    if let handoffImage = trailerController.handoffImage {
                        Image(uiImage: handoffImage)
                            .resizable()
                            .scaledToFill()
                    }
                    HeroTrailerVideoLayer(
                        controller: trailerController,
                        role: .detail
                    )
                }
                .clipped()
                .transition(.opacity)
            }
        }
        // Ignoring horizontal safe areas during a NavigationStack push can widen the page
        // proposal before the insets settle, shifting content offscreen.
        .frame(width: width)
        #if os(tvOS)
        .onChange(of: showsTrailer, initial: true) { _, showing in
            if showing { detailEntrance?.resolvedDestinationVideo() }
        }
        #endif
        .offset(y: receded ? -lift : 0)
        .animation(
            reduceMotion || pageMoves ? nil : (isMovie && !receded ? SeriesHeroRevealTransition.movieReturn : SeriesHeroRevealTransition.ambient),
            value: receded
        )
    }
}
#endif
