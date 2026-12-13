#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import MetadataKit

public struct WatchlistRemovalOverlay: View {
    public init() {}

    public var body: some View {
        ZStack {
            Color.black.opacity(0.76)
            VStack(spacing: 10) {
                ProgressView().controlSize(.large).tint(.white)
                Text(LocalizedStringResource(
                    "watchlist.status.removing", defaultValue: "Removing…",
                    comment: "Status shown over dimmed artwork while a title is being removed from the Watchlist."
                ))
                .font(.headline.weight(.semibold))
                .foregroundStyle(.white)
            }
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

/// A focusable poster/landscape card for a `MediaItem`, with artwork, a watched
/// progress bar, and title/subtitle. The standard building block of Home rows
/// and library grids.
///
/// Both card layouts keep one focus owner and one select handler. System focus
/// uses tvOS projection; Highlight and Outline retain their custom treatment.
public struct PosterCardView: View {
    public enum Style: Sendable { case poster, landscape }

    private let item: MediaItem
    private let style: Style
    private let artworkPolicy: CardArtworkPolicy
    private let spoilerSettings: SpoilerSettings
    /// Identify the card by its **show** — the show's wide artwork with its logo
    /// laid over it — instead of by the item's own thumbnail. Used by Continue
    /// Watching, where the row is one entry per show and telling the shows apart
    /// at a glance is the whole job of the card.
    private let showsSeriesArtwork: Bool
    private let textlessBackdropStore: TextlessBackdropStore
    private var textlessKey: String?
    private var textlessResolutionIdentity: String?
    private let enablesAsyncArtworkFallback: Bool
    private let reservesSubtitleSpace: Bool
    /// Caller-owned caption context without changing the navigable media item's metadata.
    private let captionSubtitle: LocalizedStringResource?
    private let compactCaptionSubtitle: CompactCardSubtitle?
    private let accessibilitySubtitle: LocalizedStringResource?
    /// Optional caller-owned context cue. It occupies the artwork's top-leading
    /// slot, leaving watch state (top-trailing) and progress (bottom) untouched.
    ///
    /// Callers distinguish localized copy from preformatted content with `Text`.
    private let statusCueText: Text?
    /// When `true`, selecting the card starts playback immediately (Continue
    /// Watching, landscape library rows) rather than opening a detail page. Such
    /// cards show the resume chip — play glyph + progress bar + time-remaining —
    /// over a soft bottom-leading scrim, matching the episode card.
    private let playsOnSelect: Bool
    /// Forces the resume chip on regardless of `playsOnSelect`, and supplies the
    /// download affordance. Needed because the chip and the tap behaviour are
    /// separate concerns: iOS/iPadOS Continue Watching cards open a detail page
    /// (so `playsOnSelect` is false) but must still SHOW resume progress — which
    /// is exactly why that treatment was missing on iOS while tvOS had it.
    private let showsResumeChipOverride: Bool
    private let downloadState: MediaDownloadBadgeState?
    /// Draws the visible "…" actions menu on the artwork. Touch surfaces opt in;
    /// tvOS leaves it off because press-and-hold is already discoverable there.
    private let showsActionsMenu: Bool
    /// Keeps a Watchlist card visibly in flight while its durable row catches up.
    private let isPendingRemoval: Bool
    private let captionHorizontalInset: CGFloat?
    private let focusRequest: UUID?
    private let onFocusRequestHandled: (() -> Void)?
    private let action: () -> Void
    private var artworkOnlyConfiguration: ArtworkOnlyConfiguration?
    @State private var artworkOnlyPlaybackHeight: CGFloat = 0

    private struct ArtworkOnlyConfiguration {
        let cornerRadius: CGFloat
        let cornerStyle: RoundedCornerStyle
        let playbackTextSize: CGFloat
        let playbackInset: CGFloat
        let showsPlaybackIndicators: Bool
        let showsCornerStatus: Bool
    }

    @PlozzCardFocus private var isFocused: Bool
    #if os(tvOS)
    @State private var detailTransitionSource = DetailTransitionSourceReference()
    #endif
    /// Source-role hint used by Continue Watching's duplicate-title protection.
    @State private var artworkAlreadyCarriesTitle = false
    @State private var resolvedLogoArtworkIdentity: String?
    #if os(tvOS)
    @State private var nativeArtworkDimming = ContinueWatchingCardShape.artworkDim(logo: nil, background: nil)
    #endif
    /// The source policy whose textless lookup settled or reached its deadline.
    @State private var settledTextlessIdentity: String?
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzArtworkSourceReady) private var artworkSourceReady
    @Environment(\.locale) private var locale
    @Environment(\.plozzShowsUnwatchedEpisodeCount) private var showsUnwatchedEpisodeCount
    @Environment(\.plozzShowsProgressBars) private var showsProgressBars
    /// Per-profile card presentation (framed glass card vs borderless artwork).
    @Environment(\.plozzCardStyle) private var cardStyle
    /// Per-profile focus treatment. With the outline off, a framed card keeps its
    /// resting surface on focus (no glass lift, so no glowing frame) and reads as
    /// focused through movement and light instead — see `plozzCardFocusLift`.
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.plozzArtworkPolicy) private var inheritedArtworkPolicy
    @Environment(\.plozzContinueWatchingPlaybackDetails) private var playbackDetails
    @Environment(\.plozzLandscapeTitleLogo) private var landscapeTitleLogo

    private var usesLandscapeTitleLogo: Bool {
        landscapeTitleLogo == .on && !showsSeriesArtwork
            && artworkPolicy.usesLandscapeKeyArt(for: item, style: style)
    }

    private var usesLogoArtwork: Bool { showsSeriesArtwork || usesLandscapeTitleLogo }

    private var usesProgressOnly: Bool {
        presentationArtworkPolicy.area == .continueWatching && playbackDetails == .progressOnly
    }

    private var usesProgressOnlyPortrait: Bool {
        showsSeriesArtwork && style == .poster && usesProgressOnly
    }

    private var needsPortraitReflection: Bool {
        !usesProgressOnlyPortrait && artworkOnlyConfiguration?.showsPlaybackIndicators != false
    }

    private var presentationArtworkPolicy: ArtworkPresentationPolicy {
        showsSeriesArtwork ? inheritedArtworkPolicy.forArea(.continueWatching) : inheritedArtworkPolicy
    }

    public init(
        item: MediaItem,
        style: Style = .poster,
        artworkPolicy: CardArtworkPolicy = .standard,
        spoilerSettings: SpoilerSettings = .default,
        showsSeriesArtwork: Bool = false,
        enablesAsyncArtworkFallback: Bool = true,
        reservesSubtitleSpace: Bool = true,
        captionSubtitle: LocalizedStringResource? = nil,
        compactCaptionSubtitle: CompactCardSubtitle? = nil,
        accessibilitySubtitle: LocalizedStringResource? = nil,
        statusCue: Text? = nil,
        playsOnSelect: Bool = false,
        showsResumeChip: Bool = false,
        downloadState: MediaDownloadBadgeState? = nil,
        showsActionsMenu: Bool = false,
        isPendingRemoval: Bool = false,
        captionHorizontalInset: CGFloat? = nil,
        focusRequest: UUID? = nil,
        onFocusRequestHandled: (() -> Void)? = nil,
        textlessBackdropStore: TextlessBackdropStore? = nil,
        action: @escaping () -> Void
    ) {
        self.item = item
        self.style = style
        self.artworkPolicy = artworkPolicy
        self.spoilerSettings = spoilerSettings
        self.showsSeriesArtwork = showsSeriesArtwork
        self.textlessBackdropStore = textlessBackdropStore ?? .shared
        self.enablesAsyncArtworkFallback = enablesAsyncArtworkFallback && artworkPolicy.allowsOnlineFallback
        self.reservesSubtitleSpace = reservesSubtitleSpace
        self.captionSubtitle = captionSubtitle
        self.compactCaptionSubtitle = compactCaptionSubtitle
        self.accessibilitySubtitle = accessibilitySubtitle
        self.statusCueText = statusCue
        self.playsOnSelect = playsOnSelect
        self.showsResumeChipOverride = showsResumeChip
        self.downloadState = downloadState
        self.showsActionsMenu = showsActionsMenu
        self.isPendingRemoval = isPendingRemoval
        self.captionHorizontalInset = captionHorizontalInset
        self.focusRequest = focusRequest
        self.onFocusRequestHandled = onFocusRequestHandled
        self.action = action
    }

    /// Spoiler masking never applies in series-artwork mode: the card carries the
    /// show's own art and its logo, so there is no episode frame on it to hide.
    /// Blurring or replacing it would only obscure the show's identity.
    private var hideThumbnail: Bool {
        !showsSeriesArtwork && spoilerSettings.shouldHideThumbnail(for: item)
    }

    private var hidesPlaybackStatus: Bool {
        hideThumbnail || presentationArtworkPolicy.area == .continueWatching
    }

    /// A poster-shaped episode card is masked by *narrowing its sources*, not by
    /// blurring what it drew.
    ///
    /// Such a card never carries the episode's own frame to begin with: poster
    /// style resolves an episode through the `.seriesPoster` placement, which is
    /// the show's poster — the same image the series' own card uses, identical for
    /// every episode of that show. Blurring it hid nothing and cost the viewer the
    /// one thing a Recently Added row exists to say: which show this is.
    ///
    /// The single leak in that ladder is its `posterURL` last resort (on Jellyfin
    /// the episode's own primary image), so the card draws
    /// ``placeholderArtworkReferences`` instead — the series-only ladder — and
    /// draws it sharp. Landscape and episode-column cards are NOT included: those
    /// paint `.episodeThumbnail`, which really is the still, and keep their mask.
    private var showsSpoilerSafePoster: Bool {
        hideThumbnail && style == .poster && item.kind == .episode
    }
    private var hideText: Bool { spoilerSettings.shouldHideText(for: item) }

    /// Whether the card's **surface** should read as focused. The glass lift is
    /// the framed card's focus outline, so with the outline turned off the
    /// surface stays exactly as it is at rest and the caption keeps its resting
    /// ink — the lift's white plate is what made dark text legible, and there is
    /// no plate now.
    private var surfaceFocused: Bool { isFocused && focusStyle.drawsFocusOutline }

    private var cardAccessibilityTitle: String? {
        #if os(tvOS)
        nativePosterTitle.resolve(locale: locale)
        #else
        nil
        #endif
    }

    private var cardAccessibilityValue: String? {
        if var accessibilitySubtitle {
            accessibilitySubtitle.locale = locale
            return String(localized: accessibilitySubtitle) // l10n:content — native accessibility boundary
        }
        let subtitle = usesProgressOnly ? cardSubtitle(showsRuntime: true)
            : (showsSeriesArtwork ? nil : subtitleText)
        guard var count = MediaPlaybackIndicatorState(item).episodeCountAccessibilityLabel(
            enabled: showsUnwatchedEpisodeCount, hidesStatus: hidesPlaybackStatus
        ) else { return subtitle }
        count.locale = locale
        let label = String(localized: count) // l10n:content — native card accessibility boundary; uses the current environment locale
        return [subtitle, label].compactMap { $0 }.joined(separator: ", ")
    }

    /// Title/subtitle colour, flipped to dark ink over a focused card's opaque
    /// "lift" surface. Centralised in `PlozzCardCaption` so every card type flips
    /// identically.
    private var titleColor: Color {
        focusStyle.usesSystemEffect ? .primary
            : PlozzCardCaption.titleColor(isFocused: surfaceFocused, reduceTransparency: reduceTransparency)
    }
    private var subtitleColor: Color {
        focusStyle.usesSystemEffect ? .secondary
            : PlozzCardCaption.subtitleColor(isFocused: surfaceFocused, reduceTransparency: reduceTransparency)
    }

    private var size: CGSize {
        metrics.artworkSize(for: style, showsSeriesArtwork: showsSeriesArtwork, playbackDetails: playbackDetails)
    }

    /// Reuses Home's artwork and playback chrome inside a caller-owned button,
    /// without installing a second focus target, context menu, or detail transition.
    public func artworkOnly(
        cornerRadius: CGFloat, cornerStyle: RoundedCornerStyle = .continuous, playbackTextSize: CGFloat, playbackInset: CGFloat,
        showsPlaybackIndicators: Bool = true, showsCornerStatus: Bool = true
    ) -> Self {
        var result = self
        result.artworkOnlyConfiguration = ArtworkOnlyConfiguration(
            cornerRadius: cornerRadius, cornerStyle: cornerStyle, playbackTextSize: playbackTextSize,
            playbackInset: playbackInset, showsPlaybackIndicators: showsPlaybackIndicators,
            showsCornerStatus: showsCornerStatus
        )
        return result
    }

    public var body: some View {
        // Share the lookup identity across this rendering and its callbacks, not
        // the answer: preparation may settle between first paint and the next read.
        var card = self
        if usesLogoArtwork, seriesSource.prefersTextlessBackdrop {
            let key = TextlessBackdropStore.key(for: item)
            card.textlessKey = key
            if enablesAsyncArtworkFallback {
                card.textlessResolutionIdentity = "\(key)|\(seriesSource.identity)"
            }
        }
        return card.renderedCard
    }

    @ViewBuilder private var renderedCard: some View {
        if let configuration = artworkOnlyConfiguration {
            artworkSurface(
                cornerRadius: configuration.cornerRadius,
                badgeInset: configuration.playbackInset,
                progressInset: configuration.playbackInset,
                showsIndicators: configuration.showsPlaybackIndicators
            )
            .fittingPortraitPlaybackReflection(
                configuration.showsPlaybackIndicators && showsSeriesArtwork && style == .poster && showsResumeChip
            )
            .environment(\.plozzArtworkArea, presentationArtworkPolicy.area)
            .onPreferenceChange(PortraitPlaybackHeightKey.self) { artworkOnlyPlaybackHeight = $0 }
            .allowsHitTesting(false)
        } else {
            interactiveCard
        }
    }

    private var interactiveCard: some View {
        cardBody
            .fittingPortraitPlaybackReflection(showsSeriesArtwork && style == .poster && showsResumeChip)
            .environment(\.plozzArtworkArea, presentationArtworkPolicy.area)
            .plozzChromeFocused(usesNativePoster ? false : isFocused)
            .mediaItemContextMenu(for: item)
            .modifier(PosterFocusBehavior(
                item: item, focus: $isFocused,
                request: focusRequest, onRequestHandled: onFocusRequestHandled
            ))
            #if os(tvOS)
            .coordinateSpace(name: detailTransitionSource.coordinateSpace)
            .background {
                PosterFocusReader(focus: $isFocused) { focused in
                    DetailTransitionSourceAnchor(
                        reference: detailTransitionSource,
                        itemKey: item.stablePresentationID,
                        cornerRadius: transitionArtworkCornerRadius,
                        isFocused: focused,
                        cardFocus: $isFocused
                    )
                }
            }
            #endif
            #if os(iOS)
            .mediaArtworkZoomOrigin(id: item.stablePresentationID)
            #endif
    }

    private var usesNativePoster: Bool {
        #if os(tvOS)
        focusStyle.usesSystemEffect && cardStyle == .borderless
        #else
        false
        #endif
    }

    @ViewBuilder
    private var cardBody: some View {
        #if os(tvOS)
        if usesNativePoster {
            nativePosterCard
        } else {
            styledCardBody
        }
        #else
        styledCardBody
        #endif
    }

    @ViewBuilder
    private var styledCardBody: some View {
        switch cardStyle {
        case .framed:
            switch style {
            case .poster:
                posterCard
            case .landscape:
                landscapeCard
            }
        case .borderless:
            borderlessCard
        }
    }

    #if os(tvOS)
    private var nativePosterTitle: NativePosterText {
        item.posterCaptionTitle(spoilerSettings: spoilerSettings)
    }

    private var nativeUsesProtectedArtwork: Bool {
        showsSpoilerSafePoster || (hideThumbnail && spoilerSettings.mode == .placeholder)
    }

    private var nativePosterTreatment: NativePosterImageTreatment {
        if usesProgressOnlyPortrait { return .original }
        if showsSeriesArtwork {
            return style == .poster ? .extendedPortrait(blurredReflection: !reduceTransparency) : .extended
        }
        if PosterCardPresentation.fitsArtwork(for: item) { return .fitted }
        return hideThumbnail && !nativeUsesProtectedArtwork ? .blurred : .original
    }

    private var nativePosterReferences: [ArtworkReference] {
        if usesLogoArtwork { return seriesArtworkReferences }
        return nativeUsesProtectedArtwork ? placeholderArtworkReferences : artworkReferences
    }

    private var nativePosterFallback: (@Sendable () async -> URL?)? {
        if usesLogoArtwork { return seriesArtworkFallback }
        return nativeUsesProtectedArtwork ? placeholderArtworkFallback : asyncArtworkFallback
    }

    private var nativePosterCard: some View {
        VStack(spacing: metrics.nativePosterCaptionSpacing) {
            FallbackAsyncImage(
                references: nativeArtworkReady ? nativePosterReferences : [],
                prefersPrimaryReference: preferredSeriesArtwork != nil || prefersLandscapeKeyArtReference,
                maxAspectRatio: posterAspectGuard,
                variant: artworkVariant,
                previewVariant: style == .poster ? .posterPreview : nil,
                artworkPolicy: cardArtworkPresentationPolicy,
                asyncFallbackURL: nativeArtworkReady ? nativePosterFallback : nil,
                onResolveReference: { reference in
                    artworkAlreadyCarriesTitle = reference.map(titleBearingArtwork.contains) ?? false
                    resolvedLogoArtworkIdentity = reference == nil ? nil : seriesSource.identity
                },
                // An artless library has empty references both before and after
                // settling; readiness must still restart its metadata fallback.
                pinIdentity: (usesLogoArtwork ? seriesSource.pinIdentity : artworkPolicy.pinIdentity(for: item))
                    + (nativeUsesProtectedArtwork ? "|protected" : "")
                    + (nativeArtworkReady ? "" : "|pending-textless"),
                content: { _ in Color.clear },
                placeholder: { Color.clear }
            )
            .resolvedBitmap { image, identity in
                NativeTVPoster(
                    image: image,
                    artworkIdentity: identity,
                    revealSubject: item.stablePresentationID,
                    treatment: nativePosterTreatment,
                    aspectRatio: borderlessAspectRatio,
                    fallbackWidth: size.width,
                    title: nativePosterTitle,
                    subtitle: cardAccessibilityValue,
                    overlay: nativePosterOverlay(hasArtwork: image != nil, unavailable: unavailable(image, identity)),
                    indicators: hidesPlaybackStatus ? nil : .media(nativePlaybackIndicators.statusOnly),
                    artworkBackground: NativePosterArtworkBackground(
                        dimming: usesLogoArtwork && !suppressesSeriesLogo ? nativeArtworkDimming : 0,
                        scrim: showsResumeChip ? resumeChipOverlay.artworkScrim
                            : nativePlaybackIndicators.withoutStatus.artworkScrim
                    ),
                    overlayContentToken: nativeOverlayContentToken(unavailable: unavailable(image, identity)),
                    focus: $isFocused,
                    source: detailTransitionSource,
                    action: selectCard
                )
                .focused($isFocused.focusState)
                .frame(maxWidth: .infinity)
            }
            if showsCaption {
                PosterFocusReader(focus: $isFocused) { focused in
                    SystemPosterCaption(
                        title: nativePosterTitle, subtitle: subtitleText,
                        reservesSubtitleSpace: reservesSubtitleSpace, isFocused: focused
                    )
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, metrics.borderlessCardSideMargin)
        .task(id: textlessResolutionIdentity) { await prepareTextlessArtwork() }
    }

    private var nativeArtworkReady: Bool { !usesLogoArtwork || textlessAnswerReady }

    private func unavailable(_ image: UIImage?, _ identity: String?) -> Bool {
        nativeArtworkReady && image == nil && identity != nil
    }

    /// Everything ``nativePosterOverlay(hasArtwork:unavailable:)`` draws from
    /// beyond the inputs ``NativePosterOverlayKey`` already compares. Focus is
    /// deliberately absent for real artwork: the overlay reads it live through
    /// ``PosterFocusReader``, so a focus move never needs to re-host it.
    private struct NativeOverlayInputs: Equatable {
        let item: MediaItem
        let style: Style
        let artworkPolicy: CardArtworkPolicy
        let presentationPolicy: ArtworkPresentationPolicy
        let spoilerSettings: SpoilerSettings
        let showsSeriesArtwork: Bool
        let showsResumeChip: Bool
        let downloadState: MediaDownloadBadgeState?
        let showsActionsMenu: Bool
        let isPendingRemoval: Bool
        let usesLogoArtwork: Bool
        let suppressesSeriesLogo: Bool
        let seriesArtworkReferences: [ArtworkReference]
        let logoScope: String?
        let captionsHidden: Bool
        let playbackHeight: CGFloat
        let showsUnwatchedEpisodeCount: Bool
        let playbackDetails: ContinueWatchingPlaybackDetails
        let landscapeTitleLogo: LandscapeTitleLogo
        let unavailable: Bool
        /// The placeholder's caption colors follow the drawn focus outline.
        let placeholderFocused: Bool
    }

    /// `nil` when the overlay draws something that can't be compared (a
    /// caller-built status cue), which keeps re-hosting it on every update.
    private func nativeOverlayContentToken(unavailable: Bool) -> NativePosterOverlayContentToken? {
        guard statusCueText == nil else { return nil }
        return NativePosterOverlayContentToken(NativeOverlayInputs(
            item: item,
            style: style,
            artworkPolicy: artworkPolicy,
            presentationPolicy: inheritedArtworkPolicy,
            spoilerSettings: spoilerSettings,
            showsSeriesArtwork: showsSeriesArtwork,
            showsResumeChip: showsResumeChip,
            downloadState: downloadState,
            showsActionsMenu: showsActionsMenu,
            isPendingRemoval: isPendingRemoval,
            usesLogoArtwork: usesLogoArtwork,
            suppressesSeriesLogo: usesLogoArtwork && suppressesSeriesLogo,
            seriesArtworkReferences: usesLogoArtwork ? seriesArtworkReferences : [],
            logoScope: usesLogoArtwork ? continueWatchingLogoScope : nil,
            captionsHidden: captionsHidden,
            playbackHeight: artworkOnlyPlaybackHeight,
            showsUnwatchedEpisodeCount: showsUnwatchedEpisodeCount,
            playbackDetails: playbackDetails,
            landscapeTitleLogo: landscapeTitleLogo,
            unavailable: unavailable,
            placeholderFocused: unavailable && !focusStyle.usesSystemEffect && surfaceFocused
        ))
    }

    private func nativePosterOverlay(hasArtwork: Bool, unavailable: Bool) -> some View {
        PosterFocusReader(focus: $isFocused) { focused in
            nativePosterIndicators(hasArtwork: hasArtwork, unavailable: unavailable)
                .plozzChromeFocused(focused)
        }
    }

    private func nativePosterIndicators(hasArtwork: Bool, unavailable: Bool) -> some View {
        ZStack {
            if unavailable {
                if PosterCardPresentation.usesFolderArtwork(for: item.kind) {
                    folderPlaceholderArtwork
                } else {
                    neutralPlaceholder
                }
            }
            if hasArtwork && usesLogoArtwork && !suppressesSeriesLogo {
                seriesLogo.attachingArtworkDimming { nativeArtworkDimming = $0 }
            }
            nativePlaybackIndicators.withoutStatus.withoutScrim
            if showsResumeChip { resumeChipOverlay.withoutScrim }
            pendingRemovalOverlay
        }
        .overlay(alignment: .topLeading) { statusCue(inset: borderlessBadgeInset) }
    }

    private var nativePlaybackIndicators: MediaCardPlaybackIndicators {
        MediaCardPlaybackIndicators(
            item: item,
            hidesStatus: hidesPlaybackStatus,
            showsProgressBar: !showsResumeChip && showsProgressBars,
            badgeInset: borderlessBadgeInset,
            progressHeight: metrics.progressBarHeight,
            progressHorizontalInset: borderlessProgressInset,
            progressBottomInset: borderlessProgressInset,
            downloadState: showsResumeChip ? nil : downloadState,
            artworkCornerRadius: PlozzTheme.Metrics.nativePosterArtworkCornerRadius
        )
    }
    #endif

    // MARK: Poster

    private func artworkSurface(
        cornerRadius: CGFloat, badgeInset: CGFloat, progressInset: CGFloat,
        showsIndicators: Bool = true
    ) -> some View {
        let cornerStyle = artworkOnlyConfiguration?.cornerStyle ?? .continuous
        return Color.clear
            .overlay { artwork }
            .overlay(alignment: .topLeading) { statusCue(inset: badgeInset) }
            .overlay {
                if showsIndicators {
                    MediaCardPlaybackIndicators(
                        item: item, hidesStatus: hidesPlaybackStatus || artworkOnlyConfiguration?.showsCornerStatus == false,
                        showsProgressBar: !showsResumeChip && showsProgressBars,
                        badgeInset: badgeInset, progressHeight: metrics.progressBarHeight,
                        progressHorizontalInset: progressInset, progressBottomInset: progressInset,
                        downloadState: showsResumeChip ? nil : downloadState,
                        artworkCornerRadius: cornerRadius
                    )
                }
            }
            .overlay { if showsIndicators { resumeChip } }
            .overlay { pendingRemovalOverlay }
            .plozzCardArtworkClip(RoundedRectangle(cornerRadius: cornerRadius, style: cornerStyle))
            .plozzMediaEdge(
                cornerRadius: cornerRadius, cornerStyle: cornerStyle,
                isEnabled: MediaArtworkPlaceholder.Symbol(for: item) == .playback
            )
    }

    private var posterCard: some View {
        VStack(alignment: .leading, spacing: metrics.posterCaptionTopSpacing) {
            Color.clear
                .aspectRatio(borderlessAspectRatio, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay {
                    artworkSurface(cornerRadius: metrics.posterArtworkCornerRadius, badgeInset: 8, progressInset: 16)
                }
                #if os(tvOS)
                .recordDetailTransitionArtwork(detailTransitionSource)
                #elseif os(iOS)
                .mediaArtworkZoomSource(cornerRadius: metrics.posterArtworkCornerRadius)
                #endif

            if !captionsHidden {
                captionBlock(inset: captionHorizontalInset ?? metrics.posterCaptionHorizontalInset, spacing: 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, metrics.posterCaptionInset)
            }
        }
        .plozzFramedMediaCard(
            innerCornerRadius: metrics.posterArtworkCornerRadius,
            isFocused: surfaceFocused
        )
        .plozzCardRasterize(reduceTransparency: reduceTransparency)
        // Resting posters carry a soft drop shadow so they read as raised cards
        // (essential in Light mode against a white background); the focused card
        // deepens it. Resting cards now wear the cheap frosted `.ultraThinMaterial`
        // (no live-glass per-frame cost), so the surface returns without the scroll
        // lag that a live resting `.glassEffect` caused.
        .plozzRestingCardShadow(isFocused: isFocused)
        .plozzCardFocusLift(
            isFocused: isFocused,
            cornerRadius: metrics.posterCardCornerRadius,
            outlineScale: PlozzTheme.Metrics.focusedCardScale
        )
        .focusableCard(
            isFocused: $isFocused, cornerRadius: metrics.posterCardCornerRadius,
            accessibilityLabel: cardAccessibilityTitle, accessibilityValue: cardAccessibilityValue, action: selectCard
        )
        .plozzCardFocusTransition(isFocused: isFocused)
    }

    private struct PosterFocusReader<Content: View>: View {
        let focus: PlozzCardFocus.Binding
        @ViewBuilder let content: (Bool) -> Content

        var body: some View { content(focus.isFocused) }
    }

    private struct PosterFocusBehavior: ViewModifier {
        let item: MediaItem
        let focus: PlozzCardFocus.Binding
        let request: UUID?
        let onRequestHandled: (() -> Void)?

        func body(content: Content) -> some View {
            content
                .preloadDetailBackdropOnFocus(for: item, isFocused: focus.isFocused)
                .onChange(of: request, initial: true) { _, request in
                    guard request != nil else { return }
                    focus.requestFocus(animated: false)
                    if focus.isFocused { onRequestHandled?() }
                }
                .onChange(of: focus.isFocused) { _, focused in
                    if focused, request != nil { onRequestHandled?() }
                }
        }
    }

    // MARK: Landscape (medium) card

    private var landscapeCard: some View {
        VStack(alignment: .leading, spacing: metrics.landscapeCaptionTopSpacing) {
            Color.clear
                .aspectRatio(borderlessAspectRatio, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay {
                    artworkSurface(cornerRadius: metrics.landscapeArtworkCornerRadius, badgeInset: 8, progressInset: 16)
                }
                #if os(tvOS)
                .recordDetailTransitionArtwork(detailTransitionSource)
                #elseif os(iOS)
                .mediaArtworkZoomSource(cornerRadius: metrics.landscapeArtworkCornerRadius)
                #endif

            if showsCaption {
                captionBlock(inset: metrics.landscapeCaptionHorizontalInset, spacing: 4)
                    .padding(.bottom, metrics.landscapeCaptionInset)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .plozzFramedMediaCard(
            innerCornerRadius: metrics.landscapeArtworkCornerRadius,
            isFocused: surfaceFocused
        )
        .plozzCardRasterize(reduceTransparency: reduceTransparency)
        .plozzRestingCardShadow(isFocused: isFocused)
        .plozzCardFocusLift(
            isFocused: isFocused,
            cornerRadius: metrics.landscapeCardCornerRadius,
            outlineScale: PlozzTheme.Metrics.mediumFocusedCardScale
        )
        .focusableCard(
            isFocused: $isFocused, cornerRadius: metrics.landscapeCardCornerRadius,
            accessibilityLabel: cardAccessibilityTitle, accessibilityValue: cardAccessibilityValue, action: selectCard
        )
        .plozzCardFocusTransition(isFocused: isFocused)
    }

    // MARK: Borderless (no card background)

    /// The "Posters" card style: no glass surface at all — just the artwork and
    /// its sub-text. The image fills the card slot (minus a small side margin that
    /// keeps cards separated), uses the platform's borderless rounding, and
    /// gains a crisp focus **outline** that hugs the artwork and scales with it on
    /// focus (plus a soft lift). The caption keeps the same horizontal clearance
    /// the framed caption uses, so text lines up with the artwork's rounded edge,
    /// and is pushed down while focused so the growing poster never crowds it.
    /// Shared by poster and landscape shapes — only aspect ratio, corner radius
    /// and focus scale differ.
    private var borderlessCard: some View {
        VStack(alignment: .leading, spacing: borderlessCaptionSpacing) {
            borderlessArtwork
            if showsCaption {
                BorderlessCardCaption(
                    title: primaryText,
                    subtitle: subtitleText,
                    horizontalInset: borderlessCaptionInset,
                    reservesSubtitleSpace: reservesSubtitleSpace,
                    isFocused: isFocused,
                    usesPosterTypography: style == .poster,
                    compactSubtitle: compactCaptionSubtitle
                )
                // Push the caption down on focus with a pure transform, never a layout
                // change: the gap slot is always reserved at its focused size (see
                // `borderlessCaptionSpacing`) and the caption rides *up* to the resting
                // gap when unfocused, dropping back down on focus. Because it's an
                // offset (like `scaleEffect`), the card's footprint is identical in both
                // states, so focusing one card can't shift the row or the page.
                .offset(y: focusStyle.usesSystemEffect || isFocused ? 0 : -captionPush)
            }
        }
        .padding(.horizontal, metrics.borderlessCardSideMargin)
        #if os(tvOS)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: nativePosterTitle.resolve(locale: locale)))
        #endif
        .focusableCard(
            isFocused: $isFocused, cornerRadius: borderlessCornerRadius,
            accessibilityValue: cardAccessibilityValue, action: selectCard)
        // A borderless card's focus halo + scale bloom extend *beyond* the layout
        // bounds. `compositingGroup` composites them as one unit without clipping;
        // `drawingGroup` (what `plozzCardRasterize` uses under Reduce Transparency)
        // would rasterize to the layout bounds and shear off the halo + bloom.
        .compositingGroup()
        .plozzCardFocusTransition(isFocused: isFocused)
    }

    /// The full-bleed artwork for a borderless card, clipped to its artwork radius
    /// with the shared focus outline + lift applied.
    private var borderlessArtwork: some View {
        Color.clear
            .aspectRatio(borderlessAspectRatio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay { artwork }
            .overlay(alignment: .topLeading) { statusCue(inset: borderlessBadgeInset) }
            .overlay {
                MediaCardPlaybackIndicators(
                    item: item,
                    hidesStatus: hidesPlaybackStatus,
                    showsProgressBar: !showsResumeChip && showsProgressBars,
                    badgeInset: borderlessBadgeInset,
                    progressHeight: metrics.progressBarHeight,
                    progressHorizontalInset: borderlessProgressInset,
                    progressBottomInset: borderlessProgressInset,
                    downloadState: showsResumeChip ? nil : downloadState,
                    artworkCornerRadius: borderlessCornerRadius
                )
            }
            .overlay { resumeChip }
            .overlay { pendingRemovalOverlay }
            .plozzCardArtworkClip(RoundedRectangle(cornerRadius: borderlessCornerRadius, style: .continuous))
            .plozzMediaEdge(
                cornerRadius: borderlessCornerRadius,
                isEnabled: MediaArtworkPlaceholder.Symbol(for: item) == .playback
            )
            #if os(tvOS)
            .recordDetailTransitionArtwork(detailTransitionSource)
            #elseif os(iOS)
            .mediaArtworkZoomSource(cornerRadius: borderlessCornerRadius)
            #endif
            .plozzFocusHalo(
                cornerRadius: borderlessCornerRadius,
                focusScale: borderlessFocusScale,
                isFocused: isFocused
            )
    }

    @ViewBuilder
    private var pendingRemovalOverlay: some View {
        if isPendingRemoval {
            WatchlistRemovalOverlay()
        }
    }

    /// Artwork↔caption gap for a borderless card. The slot is **always** reserved
    /// at its focused size (base gap + the density-scaled focus push) so the card's
    /// footprint never changes with focus; the caption itself rides up to the base
    /// gap when unfocused via a transform offset (see `borderlessCard`). Reserving
    /// the larger gap here is what keeps the row/page from shifting when a card is
    /// focused, and gives the scaled-up poster room to clear its title.
    private var borderlessCaptionSpacing: CGFloat {
        let base: CGFloat
        switch style {
        case .poster: base = metrics.posterCaptionTopSpacing
        case .landscape: base = metrics.landscapeCaptionTopSpacing
        }
        return base + captionPush
    }

    /// How far this card's caption drops on focus, for the active focus style —
    /// the highlight style grows the card further, so the caption has to clear
    /// further. Both the reserved slot above and the offset below read from here,
    /// so the card's footprint stays identical either way.
    private var captionPush: CGFloat {
        metrics.focusCaptionPush(for: focusStyle)
    }

    /// Horizontal caption clearance for a borderless card — the same optical inset
    /// the framed caption uses for this shape, so text lines up with the rounded
    /// artwork edge instead of butting against it.
    private var borderlessCaptionInset: CGFloat {
        if let captionHorizontalInset { return captionHorizontalInset }
        switch style {
        case .poster: return metrics.posterCaptionHorizontalInset
        case .landscape: return metrics.landscapeCaptionHorizontalInset
        }
    }

    private var captionTitleFontSize: CGFloat { style == .poster ? metrics.posterTitleFontSize : metrics.cardTitleFontSize }
    private var captionSubtitleFontSize: CGFloat { style == .poster ? metrics.posterSubtitleFontSize : metrics.cardSubtitleFontSize }

    /// The framed card's caption: title over subtitle, both single-line.
    ///
    /// The block spans the card's **full** content width and the lines carry
    /// their own `inset` instead. `PlozzMarqueeText` uses that clearance for
    /// native tail truncation on touch platforms and as the fade zone on tvOS.
    @ViewBuilder
    private func captionBlock(inset: CGFloat, spacing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            PlozzMarqueeText(
                text: primaryText,
                font: .system(size: captionTitleFontSize, weight: .semibold),
                color: titleColor,
                inset: inset,
                isFocused: isFocused
            )
            subtitleLine(inset: inset)
        }
    }

    @ViewBuilder
    private func subtitleLine(inset: CGFloat) -> some View {
        if let subtitleText {
            PlozzMarqueeText(
                text: Text(subtitleText),
                font: .system(size: captionSubtitleFontSize),
                color: subtitleColor,
                inset: inset,
                isFocused: isFocused,
                compactText: compactCaptionSubtitle
            )
        } else if reservesSubtitleSpace {
            Text(verbatim: " ")
                .font(.system(size: captionSubtitleFontSize))
                #if os(tvOS)
                .fixedSize(horizontal: false, vertical: true)
                #endif
                .hidden()
        }
    }

    private var borderlessCornerRadius: CGFloat {
        switch style {
        case .poster: return metrics.borderlessPosterCornerRadius
        case .landscape: return metrics.borderlessLandscapeCornerRadius
        }
    }

    /// Even inset that keeps the borderless progress bar concentric with the card's
    /// rounded corner — the same inner/outer relationship the framed card's glass
    /// ring uses: an inner shape shares a corner's centre only when its inset equals
    /// `outerRadius − innerRadius`. The bar is a capsule (corner radius =
    /// `height / 2`), so this inset makes the gap even along the bottom edge *and*
    /// around both corners. It scales with density through the corner radius and the
    /// (scaled) bar height, and is floored so it never crowds the edge.
    private var borderlessProgressInset: CGFloat {
        max(borderlessCornerRadius - metrics.progressBarHeight / 2, 12)
    }

    /// Inset that keeps the watched badge concentric with the borderless card's
    /// rounded corner. The badge is a `metrics.watchedBadgeSize` circle, so its
    /// inset is `outerRadius − radius`, matching the progress bar's even spacing.
    private var borderlessBadgeInset: CGFloat {
        max(borderlessCornerRadius - metrics.watchedBadgeSize / 2, 8)
    }

    /// Aspect ratio for the borderless full-bleed image.
    private var borderlessAspectRatio: CGFloat {
        switch style {
        case .poster: return showsSeriesArtwork ? playbackDetails.cardAspectRatio : 2.0 / 3.0
        // Matches `size`: series-artwork cards are taller than their picture.
        case .landscape: return showsSeriesArtwork
            ? ContinueWatchingCardShape.aspectRatio
            : 16.0 / 9.0
        }
    }

    /// Focus lift for a borderless image — the shared tile focus scale
    /// (`mediumFocusedCardScale`), so borderless posters, landscape cards and the
    /// circular artist/cast tiles all zoom by the same amount on focus.
    private var borderlessFocusScale: CGFloat {
        PlozzTheme.Metrics.mediumFocusedCardScale
    }

    // MARK: Text

    /// Primary line. For episodes this is always the *series* title (never the
    /// episode's own name), which is both more useful in rails like Continue
    /// Watching and inherently spoiler-safe.
    ///
    /// `Text`, not `String`: the spoiler-hidden case is our own copy
    /// (`SpoilerSettings.maskedTitle`) while the other two cases are real
    /// (content) media titles rendered verbatim — mixing them into one `String`
    /// first would hide the copy from the catalog.
    private var primaryText: Text {
        item.posterCaptionText(spoilerSettings: spoilerSettings)
    }

    /// Secondary line — subtitle facts plus card runtime/remaining when available.
    /// The runtime/"… left" is dropped when the resume chip is shown, since the
    /// chip already carries the time on the artwork (no need to repeat it here).
    private var subtitleText: String? {
        if var captionSubtitle {
            captionSubtitle.locale = locale
            return String(localized: captionSubtitle) // l10n:content — native caption/accessibility boundary, resolved with the current environment locale
        }
        return cardSubtitle(showsRuntime: !showsResumeChip)
    }

    private func cardSubtitle(showsRuntime: Bool) -> String? {
        item.posterCaptionSubtitle(showsRuntime: showsRuntime, continueWatchingSpoilers:
            presentationArtworkPolicy.area == .continueWatching && showsCaption ? spoilerSettings : nil, locale: locale)
    }

    // MARK: Resume chip

    /// The full resume chip — ▶ + progress bar + time remaining — reserved for
    /// cards that start playback the moment they're selected (Continue Watching,
    /// landscape library rows), plus hosts that explicitly opt in.
    ///
    /// Browsing cards deliberately do NOT get it. A ▶ would promise instant
    /// playback they can't deliver, and the time text can't fit beside a download
    /// badge on a poster. They show the shared full-width progress bar instead
    /// (see ``MediaCardPlaybackIndicators``), which needs no runtime metadata — so
    /// every in-progress card looks the same whether or not its runtime is known.
    @Environment(\.plozzCardCaptionsHidden) private var ordinaryCaptionsHidden
    @Environment(\.plozzContinueWatchingCaptionsHidden) private var continueWatchingCaptionsHidden
    @Environment(\.plozzContinueWatchingCaptionsHiddenWithArtworkTitle) private var continueWatchingArtworkCaptionsHidden

    private var captionsHidden: Bool {
        if presentationArtworkPolicy.area == .continueWatching {
            return showsSeriesArtwork ? continueWatchingArtworkCaptionsHidden : continueWatchingCaptionsHidden
        }
        return ordinaryCaptionsHidden
    }

    private var showsCaption: Bool { !captionsHidden }

    private var placeholderTitle: Text? {
        guard captionsHidden else { return nil }
        return showsSeriesArtwork && style == .landscape ? seriesDisplayTitle : primaryText
    }

    /// Whether the resume chip names the episode, because no caption will.
    private var chipCarriesEpisode: Bool { captionsHidden }

    private var showsResumeChip: Bool {
        (playsOnSelect || showsResumeChipOverride)
            && !usesProgressOnly
            && !hideThumbnail
            // Resume progress qualifies on its own. Gating solely on runtime text
            // meant an item whose provider didn't supply a runtime dropped to the
            // plain full-width progress bar, so a Continue Watching row mixed the
            // two treatments depending on metadata the viewer can't see.
            && (item.cardRuntimeText != nil
                || item.resumeProgressFraction != nil
                || downloadState != nil
                || showsActionsMenu
                // A resumable item whose duration was never learned has NEITHER a
                // runtime nor a fraction — a share only learns one by playing the
                // file once, and a record written before that carries neither. The
                // item is still genuinely resumable, and dropping the chip left a
                // bare poster in Continue Watching: no progress, no play glyph and
                // no episode designation, next to the same episode's fully-dressed
                // card from another server.
                || item.resumePosition != nil
                // The designation alone is worth a chip on a series-artwork card,
                // where it is the only thing naming the episode. `ResumeChipOverlay`
                // already draws exactly this case (see its `hasBottomChrome`); this
                // outer gate simply never let it through.
                || ((showsSeriesArtwork || captionsHidden) && item.seasonEpisodeLabel != nil))
    }

    /// The shared resume affordance — identical to the episode card's overlay.
    @ViewBuilder
    private var resumeChip: some View {
        if showsResumeChip {
            resumeChipOverlay
        }
    }

    private var resumeChipOverlay: ResumeChipOverlay {
        ResumeChipOverlay(
            item: item,
            downloadState: downloadState,
            showsMenu: showsActionsMenu,
            // Keep episode identity on the artwork when captions are hidden.
            detailText: chipCarriesEpisode ? item.seasonEpisodeLabel : nil,
            showsPlayGlyphWhenIdle: showsSeriesArtwork,
            // The reflection already darkens this region; avoid compounding it
            // with the stronger scrim used by ordinary browsing cards.
            bottomScrimStart: showsSeriesArtwork ? ContinueWatchingCardShape.scrimStart : nil,
            bottomScrimDepth: showsSeriesArtwork ? ContinueWatchingCardShape.scrimDepth : nil,
            compactHorizontalLayout: showsSeriesArtwork && style == .poster
        )
        .fittingPlaybackText(
            size: artworkOnlyConfiguration?.playbackTextSize,
            inset: artworkOnlyConfiguration?.playbackInset
        )
    }

    // MARK: Artwork
    private var artworkReferences: [ArtworkReference] {
        artworkPolicy.references(for: item, style: style, policy: presentationArtworkPolicy)
    }

    private var cardArtworkPresentationPolicy: ArtworkPresentationPolicy {
        guard !usesLogoArtwork else { return seriesSource.policy }
        return artworkPolicy.presentationPolicy(for: item, style: style, inheriting: presentationArtworkPolicy)
    }

    private var prefersLandscapeKeyArtReference: Bool {
        !usesLogoArtwork && artworkPolicy.prefersPrimaryReference(
            for: item, style: style, policy: presentationArtworkPolicy
        )
    }

    @ViewBuilder
    private var artwork: some View {
        if artworkSourceReady { resolvedArtwork } else { palette.fill }
    }

    private var transitionArtworkCornerRadius: CGFloat {
        if cardStyle == .borderless { return borderlessCornerRadius }
        return style == .poster
            ? metrics.posterArtworkCornerRadius
            : metrics.landscapeArtworkCornerRadius
    }

    private func selectCard() {
        #if os(tvOS)
        if !playsOnSelect { detailTransitionSource.prepare(for: item) }
        #endif
        action()
    }

    @ViewBuilder
    private var resolvedArtwork: some View {
        if PosterCardPresentation.usesFolderArtwork(for: item.kind) {
            folderArtwork
        } else if usesLogoArtwork {
            seriesArtwork
        } else if showsSpoilerSafePoster {
            // Series art, unblurred — see `showsSpoilerSafePoster`. Both spoiler
            // modes land here: `.placeholder` asked for series art already, and
            // `.blur` was only ever blurring series art too.
            placeholderArtwork
        } else if hideThumbnail {
            switch spoilerSettings.mode {
            case .blur:
                realArtwork
            case .placeholder:
                placeholderArtwork
            }
        } else if artworkReferences.isEmpty && asyncArtworkFallback == nil {
            // No real art candidates and no last-resort resolver — e.g. an
            // un-enriched SMB card in the browse grid (async fallback disabled).
            // Render the neutral placeholder DIRECTLY instead of going through
            // FilteredArtworkImage, which would spin up a per-card `.task` and flip
            // gray→placeholder. On an SMB library with many unmatched items that
            // removes a live task from every posterless cell during scroll.
            neutralPlaceholder
        } else {
            realArtwork
        }
    }

    @ViewBuilder
    private var folderArtwork: some View {
        if artworkReferences.isEmpty && asyncArtworkFallback == nil {
            folderPlaceholderArtwork
        } else {
            realArtwork
        }
    }

    private var folderPlaceholderArtwork: some View {
        FolderPlaceholderArtwork(
            foreground: titleColor,
            background: titleColor.opacity(0.08),
            isFocused: isFocused,
            iconSize: PosterCardPresentation.folderIconSize(for: style),
            title: placeholderTitle
        )
    }

    private var folderBadgeInset: CGFloat {
        cardStyle == .borderless ? borderlessBadgeInset : 8
    }

    var realArtwork: some View {
        FallbackAsyncImage(
            references: artworkReferences,
            prefersPrimaryReference: prefersLandscapeKeyArtReference,
            maxAspectRatio: posterAspectGuard,
            variant: artworkVariant,
            previewVariant:
                style == .poster ? .posterPreview : nil,
            artworkPolicy: cardArtworkPresentationPolicy,
            asyncFallbackURL: asyncArtworkFallback,
            // Required even when `artworkReferences` is empty: the async fallback
            // is title-specific, so its task/memo identity has to be too.
            // Otherwise every posterless card shares one empty-reference key and
            // inherits whichever fallback image resolved first.
            pinIdentity: artworkPolicy.pinIdentity(for: item),
            content: { image in
                image.resizable()
                    .aspectRatio(contentMode: PosterCardPresentation.fitsArtwork(for: item) ? .fit : .fill)
                    .blur(radius: hideThumbnail && spoilerSettings.mode == .blur ? 28 : 0)
                    .overlay(alignment: .topTrailing) {
                        if PosterCardPresentation.usesFolderArtwork(for: item.kind) {
                            FolderNavigationBadge(size: metrics.folderNavigationBadgeSize)
                                .padding(folderBadgeInset)
                        }
                    }
            },
            placeholder: {
                if PosterCardPresentation.usesFolderArtwork(for: item.kind) {
                    folderPlaceholderArtwork
                } else {
                    neutralPlaceholder
                }
            }
        )
        .revealingVisiblePoster()
    }

    private var artworkVariant: ArtworkImageVariant {
        switch style {
        case .poster: return .posterCard
        case .landscape: return .landscapeCard
        }
    }

    /// The async (TMDb) last-resort source for whichever card shape this is: a
    /// vertical poster for poster cards, a wide backdrop for landscape cards. For
    /// a landscape *episode* card it first tries the real per-episode still (a
    /// genuine thumbnail), then falls back to the show's backdrop — anime via
    /// Shoko/AniDB usually ship no per-episode image, so TMDb supplies it.
    var asyncArtworkFallback: (@Sendable () async -> URL?)? {
        guard enablesAsyncArtworkFallback else { return nil }
        guard let inner = artworkPolicy.artworkFallback(
            for: item, style: style, policy: presentationArtworkPolicy
        ) else { return nil }
        // Bound concurrent grid-card resolutions so a large un-enriched library
        // (SMB) can't flood the metadata network + ArtworkRouter actor while
        // scrolling. Skip the network call entirely if this card scrolled away
        // (its .task was cancelled) before a permit freed up.
        return {
            await ArtworkSession.artworkResolveLimiter.run {
                if Task.isCancelled { return nil }
                return await inner()
            }
        }
    }

    /// A lightweight *series-level* item synthesized from an episode, used only to
    /// resolve a wide series hero (TMDb backdrop or the keyless AniList banner) as
    /// a guaranteed non-blank fallback for episode cards. Child IDs must be
    /// scoped before changing the kind, or metadata providers treat an episode's
    /// external ID as an authoritative series ID.
    ///
    /// Internal rather than private so `EpisodeColumnCard` can resolve spoiler-safe
    /// series art through the same synthesized item.
    static func seriesArtworkItem(for episode: MediaItem) -> MediaItem {
        ArtworkRouter.seriesArtworkItem(for: episode)
    }

    private var posterAspectGuard: CGFloat? {
        PosterCardPresentation.maximumAspectRatio(for: item, style: style)
    }

    /// Spoiler-safe art for `.placeholder` mode: only ever **series-level** art,
    /// never the real episode frame.
    ///
    /// This deliberately mirrors `realArtwork`'s shape — server art first, then an
    /// `ArtworkRouter` last resort — because for a long time it did not. It read a
    /// single URL and fell straight through to a grey box, which made
    /// `.placeholder` strictly worse than `.blur` for art coverage. Worse,
    /// `fallbackArtworkURL` was only ever populated by Jellyfin, so on Plex and
    /// direct shares that grey box was *every* hidden episode.
    ///
    /// Nothing here may reach for `posterURL`/`backdropURL`: on Jellyfin those are
    /// the episode's own primary and backdrop images — exactly what this mode
    /// exists to hide. Only fields documented as parent/series-scoped qualify.
    private var placeholderArtwork: some View {
        FallbackAsyncImage(
            references: placeholderArtworkReferences,
            maxAspectRatio: posterAspectGuard,
            variant: artworkVariant,
            asyncFallbackURL: placeholderArtworkFallback,
            pinIdentity: artworkPolicy.pinIdentity(for: item)
        ) {
            neutralPlaceholder
        }
        .revealingVisiblePoster()
    }

    /// Server-supplied series art, ordered for this card's shape: a poster card
    /// wants the show's vertical poster, a landscape card its wide backdrop. Each
    /// keeps the other as a last resort — a cropped poster still identifies the
    /// show, and a blank card does not.
    private var placeholderArtworkReferences: [ArtworkReference] {
        item.seriesArtworkReferences(prefersPortrait: style == .poster)
    }

    /// Last-resort series art from the metadata router, so a show whose server
    /// carries no art at all still gets a recognisable card. Asks only for
    /// **series-scoped** kinds against a synthesized series item — never
    /// `.thumbnail`, which resolves the episode's own still.
    private var placeholderArtworkFallback: (@Sendable () async -> URL?)? {
        guard enablesAsyncArtworkFallback else { return nil }
        let snapshot = item
        let placements: [ArtworkPlacement] = style == .poster
            ? [.seriesPoster] : [.detailBackdrop, .seriesPoster]
        let language = presentationArtworkPolicy.artworkLanguage
        return {
            await ArtworkSession.artworkResolveLimiter.run {
                if Task.isCancelled { return nil }
                return await ArtworkRouter.shared.artworkURL(for: snapshot, placements: placements, language: language)
            }
        }
    }

    /// Neutral stand-in when a card has no artwork. Uses the shared
    /// `MediaArtworkPlaceholder` so every surface looks identical, tinted with
    /// the caption colour so it flips on focus and respects reduced-transparency.
    private var neutralPlaceholder: some View {
        let radius = cardStyle == .framed
            ? (style == .poster ? metrics.posterArtworkCornerRadius : metrics.landscapeArtworkCornerRadius)
            : borderlessCornerRadius
        return MediaArtworkPlaceholder(
            tint: subtitleColor, symbol: .init(for: item), cornerRadius: artworkOnlyConfiguration?.cornerRadius ?? radius,
            cornerStyle: artworkOnlyConfiguration?.cornerStyle ?? .continuous,
            title: placeholderTitle, titleColor: titleColor
        )
    }

    // MARK: Series-identified artwork (Continue Watching)

    /// The show's own wide art with its logo laid over it.
    ///
    /// Continue Watching is one entry per show, so what the card has to answer
    /// first is "which show is this" — and a row of episode stills from shows the
    /// viewer is part-way through answers that poorly, because mid-episode frames
    /// from different shows look alike. The show's art plus its logo is the same
    /// thing a shelf of DVD spines does.
    /// The show's own wide art with its logo laid over it.
    ///
    /// Nothing is drawn until we know **which** picture this card should use.
    /// Textless art is this feature's primary source and the server's art is its
    /// fallback, so painting the server's first and correcting later has the
    /// relationship backwards: it puts a picture on screen that the card may be
    /// about to replace, and a replacement the viewer can see is a defect however
    /// smoothly it is done.
    ///
    /// This costs nothing on the path that matters. Answers are read back from
    /// disk synchronously, so on every launch after a show's first appearance
    /// ``TextlessBackdropStore/hasAnswer(for:)`` is already true on the first
    /// frame and the picture goes straight up. Only a show being seen for the
    /// very first time waits, and it waits showing the same blank artwork surface
    /// every card already shows while its art loads — not the wrong picture.
    private var seriesArtwork: some View {
        Group {
            if textlessAnswerReady {
                seriesArtworkPicture
            } else {
                palette.fill
            }
        }
        // Settles this show's source, then lets the body re-read it. A plain
        // synchronous read gives SwiftUI nothing to invalidate on, so without this
        // the answer would land in a dictionary no view was watching.
        .task(id: textlessResolutionIdentity) { await prepareTextlessArtwork() }
        // Logos carry no text for VoiceOver; identify the artwork even when captions are hidden.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(seriesDisplayTitle)
    }

    private var textlessOutcome: TextlessBackdropStore.Outcome? {
        textlessKey.flatMap { textlessBackdropStore.outcome(forKey: $0) }
    }

    private func prepareTextlessArtwork() async {
        guard let key = textlessKey, let identity = textlessResolutionIdentity,
              textlessOutcome == nil else { return }
        textlessBackdropStore.warm(for: item, variant: artworkVariant)
        await Self.settleTextlessAnswer(forKey: key, store: textlessBackdropStore)
        guard !Task.isCancelled else { return }
        settledTextlessIdentity = identity
    }

    /// Waits for this show's artwork source to be decided, but never indefinitely.
    ///
    /// A lookup that cannot finish — no network, a provider that is down, TMDb
    /// switched off entirely — must not leave the card blank. Past the deadline
    /// the server's art is used, which is exactly its job: the fallback for when
    /// nothing better can be had.
    private static func settleTextlessAnswer(forKey key: String, store: TextlessBackdropStore) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await store.answerSettled(forKey: key) }
            group.addTask {
                try? await Task.sleep(nanoseconds: textlessAnswerDeadlineNanoseconds)
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// Long enough for a cache hit or a prompt lookup, short enough that a card
    /// which will never get an answer is not visibly stalled.
    private static let textlessAnswerDeadlineNanoseconds: UInt64 = 3_000_000_000

    /// A prior show's or profile's completed wait cannot release this lookup early.
    private var textlessAnswerReady: Bool {
        textlessResolutionIdentity == nil || settledTextlessIdentity == textlessResolutionIdentity || textlessOutcome != nil
    }

    private var seriesArtworkPicture: some View {
        FallbackAsyncImage(
            references: seriesArtworkReferences,
            prefersPrimaryReference: preferredSeriesArtwork != nil,
            maxAspectRatio: posterAspectGuard,
            variant: artworkVariant,
            artworkPolicy: seriesSource.policy,
            asyncFallbackURL: seriesArtworkFallback,
            onResolveReference: { reference in
                artworkAlreadyCarriesTitle = reference.map(titleBearingArtwork.contains) ?? false
                resolvedLogoArtworkIdentity = reference == nil ? nil : seriesSource.identity
            },
            pinIdentity: seriesSource.pinIdentity,
            // The card is taller than the picture, so the picture is laid in at
            // its own shape and the band left underneath is filled with a
            // mirrored continuation of it — never by cropping the sides down to
            // the card's shape, which on a backdrop means cutting a fifth of the
            // frame off, and never by the blurred blow-up that costs the picture
            // its whole lower half.
            content: { image in
                Group {
                    if usesLandscapeTitleLogo {
                        image.resizable().aspectRatio(contentMode: .fill)
                    } else if style == .poster {
                        ExtendedArtworkFill(
                            image: image, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
                            minimumReflectionShare: needsPortraitReflection
                                ? PlozzTheme.Metrics.continueWatchingPortraitReflectionShare : 0,
                            progressivelyBlursReflection: !reduceTransparency && needsPortraitReflection
                        )
                    } else {
                        ExtendedArtworkFill(image: image)
                    }
                }
                .overlay { if !suppressesSeriesLogo { seriesLogo } }
            }
        ) {
            neutralPlaceholder
        }
        .revealingVisiblePoster()
    }

    private var titleBearingArtwork: Set<ArtworkReference> {
        PosterCardPresentation.titleBearingArtwork(for: item)
    }

    private var suppressesSeriesLogo: Bool {
        seriesSource.suppressesLogo(
            artworkAlreadyCarriesTitle: artworkAlreadyCarriesTitle,
            hasCurrentArtwork: !usesLandscapeTitleLogo || resolvedLogoArtworkIdentity == seriesSource.identity,
            textlessBackdropSuppressesLogo: textlessOutcome?.suppressesLogo(for: item) == true
        )
    }

    /// For an episode this is the spoiler-safe series ladder (never the episode's
    /// own frame). A movie or series already *is* the show, so it keeps its own
    /// art.
    ///
    /// A known-textless backdrop leads, because this card draws the show's logo
    /// over its picture and the server's own art frequently has the title baked
    /// in — which prints the name twice. See ``TextlessBackdropStore`` for why the
    /// answer is fetched rather than inferred, and why reading it here (during
    /// body, synchronously) is what keeps the switch invisible.
    private var seriesArtworkReferences: [ArtworkReference] {
        seriesSource.references(textlessBackdrop: textlessOutcome?.backdrop)
    }

    private var seriesSource: ContinueWatchingArtworkSource {
        ContinueWatchingArtworkSource(
            item: item, style: style, policy: presentationArtworkPolicy,
            cardPolicy: artworkPolicy, enablesAsyncArtworkFallback: enablesAsyncArtworkFallback,
            titleLogo: usesLandscapeTitleLogo ? landscapeTitleLogo : nil
        )
    }

    private var preferredSeriesArtwork: ArtworkReference? {
        guard usesLogoArtwork else { return nil }
        return seriesSource.primaryReference(textlessBackdrop: textlessOutcome?.backdrop)
    }

    private var seriesArtworkFallback: (@Sendable () async -> URL?)? {
        seriesSource.fallback()
    }

    @Environment(\.continueWatchingLogoScope) private var continueWatchingLogoScope

    private var seriesLogo: ContinueWatchingSeriesLogo {
        ContinueWatchingSeriesLogo(
            title: seriesDisplayTitle,
            logoReferences: seriesSource.logoReferences,
            artworkReferences: seriesArtworkReferences,
            artworkVariant: artworkVariant,
            asyncFallbackURL: seriesLogoFallback,
            logoVisit: seriesSource.logoVisit(in: continueWatchingLogoScope),
            bottomContentInset: artworkOnlyConfiguration?.showsPlaybackIndicators == true && showsResumeChip
                ? artworkOnlyPlaybackHeight : 0
        )
    }

    /// The show's name: an episode's owning series, otherwise the item's own.
    ///
    /// `Text` rather than `String`: the masked case is our own copy, and the other
    /// two are media titles rendered verbatim. The choice itself is
    /// ``PosterCardPresentation/seriesArtworkTitleSource(kind:hasSeriesTitle:hidesText:)``
    /// so the spoiler rule is unit-tested without rendering.
    private var seriesDisplayTitle: Text {
        switch PosterCardPresentation.seriesArtworkTitleSource(
            kind: item.kind,
            hasSeriesTitle: !(item.parentTitle ?? "").isEmpty,
            hidesText: hideText
        ) {
        case .seriesTitle:
            return Text(verbatim: item.parentTitle ?? item.title)
        case .maskedEpisode:
            return Text(spoilerSettings.maskedTitle(for: item))
        case .ownTitle:
            return Text(verbatim: item.title)
        }
    }

    /// Router-resolved logo, for the many libraries whose server carries none.
    /// Bounded by the shared resolve limiter so a scrolling row can't fire one
    /// lookup per card at once.
    private var seriesLogoFallback: HeroLogoFallback? {
        seriesSource.logoFallback()
    }

    // MARK: Progress

    @ViewBuilder
    private func statusCue(inset: CGFloat) -> some View {
        if let statusCueText {
            statusCueText
                .font(.system(size: metrics.cardStatusCueFontSize, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, metrics.cardStatusCueHorizontalPadding)
                .padding(.vertical, metrics.cardStatusCueVerticalPadding)
                .background(.black.opacity(0.72), in: Capsule(style: .continuous))
                .padding(inset)
                .accessibilityLabel(statusCueText)
        }
    }

}

/// Logo and backdrop analysis must invalidate only the overlay, not its native poster host.
struct ContinueWatchingSeriesLogo: View {
    let title: Text
    let logoReferences: [ArtworkReference]
    let artworkReferences: [ArtworkReference]
    let artworkVariant: ArtworkImageVariant
    let asyncFallbackURL: HeroLogoFallback?
    var logoVisit: DetailLogoVisit? = nil
    var bottomContentInset: CGFloat = 0
    var onArtworkDimming: ((CGFloat) -> Void)?

    @Environment(\.plozzMetrics) private var metrics
    @State private var logoTone: ResolvedLogoTone?
    @State private var artworkTone: HeroBackgroundSample?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let logoStageHeight = max(0, height - bottomContentInset)
            let stage = logoStageHeight * ContinueWatchingCardShape.mirrorLine
            let box = ContinueWatchingCardShape.logoBox(
                cardWidth: width, stage: stage, edgeInset: metrics.resumeChipInset
            )
            ZStack(alignment: .top) {
                if onArtworkDimming == nil {
                    Color.black.opacity(artworkDimming)
                        .animation(.easeOut(duration: 0.25), value: logoTone)
                        .animation(.easeOut(duration: 0.25), value: artworkTone)
                }
                HeroLogoArtwork(
                    references: logoReferences,
                    asyncFallbackURL: asyncFallbackURL,
                    maxWidth: box.width,
                    maxHeight: box.height,
                    presentationPolicy: .whenResolved,
                    alignment: .center,
                    haloStyle: .gentle,
                    logoNeedsHelp: logoNeedsHelp,
                    onResolve: { logoTone = $0 }
                ) {
                    title
                        .font(.system(size: max(17, width * 0.092), weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .shadow(color: .black.opacity(0.65), radius: 6, y: 2)
                        .padding(.horizontal, width * 0.08)
                }
                // The card's artwork is darkened independently of the page theme.
                .environment(\.colorScheme, .dark)
                .environment(\.detailLogoVisit, logoVisit)
                .frame(width: width, height: box.height)
                .offset(y: logoStageHeight * ContinueWatchingCardShape.logoCenter - box.height / 2)
            }
            .frame(width: width, height: height, alignment: .top)
        }
        .allowsHitTesting(false)
        .onChange(of: artworkDimming, initial: true) { _, value in onArtworkDimming?(value) }
        .task(id: artworkReferences.map(\.privacySafeIdentity).joined(separator: "|")) {
            artworkTone = await HeroBackgroundSampler.sample(
                references: artworkReferences,
                region: ContinueWatchingCardShape.logoSampleRegion,
                variant: artworkVariant
            )
        }
    }

    private var logoNeedsHelp: Double? {
        guard let logoTone, let artworkTone else { return nil }
        return 1 - ContinueWatchingCardShape.separation(logo: logoTone, background: artworkTone)
    }

    private var artworkDimming: CGFloat {
        ContinueWatchingCardShape.artworkDim(logo: logoTone, background: artworkTone)
    }

    func attachingArtworkDimming(_ update: @escaping (CGFloat) -> Void) -> Self {
        var result = self
        result.onArtworkDimming = update
        return result
    }
}

/// Pure presentation policy so folder treatment stays testable without rendering
/// SwiftUI. Folders retain the shared poster footprint/focus mechanics but never
/// look like playable, unwatched media.
enum PosterCardPresentation {
    static func fitsArtwork(for item: MediaItem) -> Bool {
        item.isPersonalVideo || fitsContainerArtwork(for: item.kind)
    }

    static func maximumAspectRatio(for item: MediaItem, style: PosterCardView.Style) -> CGFloat? {
        style == .poster && !item.isPersonalVideo && !preservesContainerArtwork(for: item.kind) ? 0.9 : nil
    }

    static func fitsContainerArtwork(for kind: MediaItemKind) -> Bool {
        kind == .playlist || kind == .folder
    }

    /// Accept custom container covers regardless of aspect ratio, even when cropped to fill.
    static func preservesContainerArtwork(for kind: MediaItemKind) -> Bool {
        kind == .collection || kind == .playlist || kind == .folder
    }

    /// Roles that commonly carry title text, not pixel-level text detection.
    /// This hint prefers cleaner backgrounds and protects Continue Watching from
    /// duplicate titles; it must not veto an explicit row-logo choice.
    /// Genre or provider identity cannot establish whether an image contains text.
    static func titleBearingArtwork(for item: MediaItem) -> Set<ArtworkReference> {
        var titled: Set<ArtworkReference> = []
        if let poster = item.seriesPosterURL { titled.insert(.remote(poster)) }
        // A movie or series shows its own art, where `posterURL` is the poster.
        if item.kind != .episode, let poster = item.posterURL { titled.insert(.remote(poster)) }
        item.artworkSelections
            .filter { [.seriesPoster, .poster, .landscapeCard].contains($0.placement) }
            .flatMap(\.references)
            .forEach { titled.insert($0) }
        return titled
    }

    static func continueWatchingPrimaryReference(
        for item: MediaItem, policy: ArtworkPresentationPolicy, textlessBackdrop: URL?
    ) -> ArtworkReference? {
        guard policy.prefersTextlessArtwork else { return nil }
        if let textlessBackdrop { return .remote(textlessBackdrop) }
        guard policy.settings.preference(in: .continueWatching) == .recommended else { return nil }
        // Recommended falls back to a library background, not a metadata poster
        // with its title baked in. An explicit provider preference remains provider-first.
        if item.kind == .episode {
            if let sidecar = item.seriesArtworkReferences().first(where: {
                guard case .networkFile(let file) = $0, let dimensions = file.dimensions else { return false }
                return dimensions.aspectRatio > 1
            }) {
                return sidecar
            }
            return item.libraryArtworkURL(item.fallbackArtworkURL).map(ArtworkReference.remote)
        }
        return item.artworkReferences(for: .detailBackdrop, preferringLibrarySelection: true).first
    }

    /// Puts a known-textless backdrop at the head of the candidate ladder.
    ///
    /// The server's art stays in the list rather than being replaced: "textless"
    /// is a claim about the URL we resolved, not a promise that it will load, and
    /// a card that fails to a blank is worse than one that shows a doubled title.
    /// It is de-duplicated because the server's backdrop and the resolved one are
    /// occasionally the same picture, and a list that names it twice would make
    /// the retry loop try it twice before moving on.
    static func preferringTextless(
        _ textless: URL?,
        over ladder: [ArtworkReference]
    ) -> [ArtworkReference] {
        guard let textless else { return ladder }
        let clean = ArtworkReference.remote(textless)
        return [clean] + ladder.filter { $0 != clean }
    }


    enum SeriesArtworkTitleSource: Equatable {
        /// The owning series' name (`parentTitle`).
        case seriesTitle
        /// The item's own title — correct for a movie or series, which *is* the
        /// show.
        case ownTitle
        /// A spoiler-safe stand-in ("Episode 5").
        case maskedEpisode
    }

    /// Picks the title a series-artwork card may draw.
    ///
    /// The episode branch is the load-bearing one. An episode that arrives with no
    /// `parentTitle` has no show name to fall back to, and its own `title` is the
    /// *episode's* title — precisely what spoiler protection exists to keep off
    /// the screen. Drawing it here, in the largest type on the card, would be a
    /// worse leak than the thumbnail this mode replaced, so it masks instead.
    static func seriesArtworkTitleSource(
        kind: MediaItemKind,
        hasSeriesTitle: Bool,
        hidesText: Bool
    ) -> SeriesArtworkTitleSource {
        guard kind == .episode else { return .ownTitle }
        if hasSeriesTitle { return .seriesTitle }
        return hidesText ? .maskedEpisode : .ownTitle
    }

    static func usesFolderArtwork(for kind: MediaItemKind) -> Bool {
        kind == .folder
    }

    static func showsWatchStatus(for kind: MediaItemKind) -> Bool {
        kind != .folder && kind != .collection && kind != .playlist
    }

    static func showsPlaybackIndicators(for kind: MediaItemKind) -> Bool {
        showsWatchStatus(for: kind)
    }

    static func folderIconSize(for style: PosterCardView.Style) -> CGFloat {
        switch style {
        case .poster: return 48
        case .landscape: return 52
        }
    }

    static func folderIconOpacity(isFocused: Bool) -> Double {
        isFocused ? 0.52 : 0.4
    }
}

/// Folder names stay in the caption when enabled, otherwise inside the placeholder.
struct FolderPlaceholderArtwork: View {
    let foreground: Color
    let background: Color
    let isFocused: Bool
    let iconSize: CGFloat
    let title: Text?

    var body: some View {
        ZStack {
            background
            ArtworkPlaceholderContent(
                title: title, foreground: foreground,
                symbol: Image(systemName: "folder.fill")
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: iconSize, weight: .medium))
                    .foregroundStyle(
                        foreground.opacity(
                            PosterCardPresentation.folderIconOpacity(isFocused: isFocused)
                        )
                    )
            )
        }
        .accessibilityHidden(true)
    }
}

/// Small navigation cue over recognized folder artwork. Its geometry mirrors the
/// existing watched badge, but keeps a neutral scrim so it cannot be mistaken for
/// playback state.
struct FolderNavigationBadge: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "folder.fill")
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(.black.opacity(0.72), in: Circle())
            .overlay {
                Circle()
                    .strokeBorder(.white.opacity(0.4), lineWidth: max(1.5, size * 0.04))
            }
            .shadow(color: .black.opacity(0.4), radius: size * 0.08, y: size * 0.026)
            .accessibilityHidden(true)
    }
}

public extension View {
    /// Ordinary SwiftUI focus for surfaces that supply their own focus visuals.
    func focusableCard(
        isFocused: FocusState<Bool>.Binding,
        cornerRadius: CGFloat,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        #if os(tvOS)
        contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .focusable(isEnabled)
            .focused(isFocused)
            .focusEffectDisabled()
            .onTapGesture(perform: action)
            .disabled(!isEnabled)
            .accessibilityAddTraits(.isButton)
        #else
        contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        #endif
    }

    /// Media-card focus with separate native observations and explicit requests.
    func focusableCard(
        isFocused: PlozzCardFocus.Binding,
        cornerRadius: CGFloat,
        isEnabled: Bool = true,
        nativeFocusInContent: Bool = false,
        accessibilityLabel: String? = nil,
        accessibilityValue: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        #if os(tvOS)
        modifier(CardFocusOwner(
            isFocused: isFocused, cornerRadius: cornerRadius, isEnabled: isEnabled,
            nativeFocusInContent: nativeFocusInContent,
            accessibilityLabel: accessibilityLabel, accessibilityValue: accessibilityValue,
            action: action
        ))
        #else
        contentShape(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
        #endif
    }
}

#if os(tvOS)
private struct CardFocusOwner: ViewModifier {
    let isFocused: PlozzCardFocus.Binding
    let cornerRadius: CGFloat
    let isEnabled: Bool
    let nativeFocusInContent: Bool
    let accessibilityLabel: String?
    let accessibilityValue: String?
    let action: () -> Void
    @Environment(\.plozzCardFocusStyle) private var style
    @Environment(\.isEnabled) private var parentEnabled

    func body(content: Content) -> some View {
        if style.usesSystemEffect {
            if nativeFocusInContent {
                content.disabled(!isEnabled || !parentEnabled)
            } else {
                NativeTVCard(
                    content: content, focus: isFocused,
                    isEnabled: isEnabled && parentEnabled, action: action,
                    accessibilityLabel: accessibilityLabel, accessibilityValue: accessibilityValue
                )
                    .focused(isFocused.focusState)
            }
        } else {
            content
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .focusable(isEnabled)
                .focused(isFocused.focusState)
                .focusEffectDisabled()
                .onTapGesture(perform: action)
                .disabled(!isEnabled)
                .accessibilityAddTraits(.isButton)
                .modifier(CardAccessibilityMetadata(
                    label: accessibilityLabel.map { Text(verbatim: $0) },
                    value: accessibilityValue.map { Text(verbatim: $0) }
                ))
        }
    }
}

private struct CardAccessibilityMetadata: ViewModifier {
    let label: Text?
    let value: Text?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let label {
            content.accessibilityLabel(label)
                .accessibilityValue(value ?? Text(verbatim: ""))
        } else {
            content
        }
    }
}
#endif

public extension MediaItem {
    func posterCaptionText(spoilerSettings: SpoilerSettings) -> Text {
        if kind == .episode, let parentTitle, !parentTitle.isEmpty {
            return Text(verbatim: parentTitle)
        }
        if spoilerSettings.shouldHideText(for: self) {
            return Text(spoilerSettings.maskedTitle(for: self))
        }
        return Text(verbatim: title)
    }

    /// For cards with the series as their heading. Don't repeat the episode's
    /// name when it's already the heading, or expose it when spoilers are hidden.
    func episodeCaptionDetail(spoilers: SpoilerSettings) -> String? {  // l10n:content — provider episode title and formatted season/episode code
        guard kind == .episode else { return nil }
        let code = seasonEpisodeLabel
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoilers.shouldHideText(for: self), let parentTitle, !parentTitle.isEmpty,
              !name.isEmpty, name != parentTitle, name != code else { return code }
        return [code, name].compactMap { $0 }.joined(separator: " · ")
    }

    /// Shared provider metadata for SwiftUI cards and native library cells.
    func posterCaptionSubtitle(showsSubtitle: Bool = true, showsRuntime: Bool = true, // l10n:content — joins provider metadata and locale-resolved remaining time for native captions
                               continueWatchingSpoilers: SpoilerSettings? = nil, locale: Locale = .current) -> String? {
        var parts: [String] = []
        if showsSubtitle, let spoilers = continueWatchingSpoilers, seasonEpisodeLabel != nil,
           let episode = episodeCaptionDetail(spoilers: spoilers) {
            parts.append(episode)
        } else if showsSubtitle, let subtitle = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !subtitle.isEmpty {
            parts.append(subtitle)
        }
        if showsRuntime, let runtime = cardRuntimeText?.trimmingCharacters(in: .whitespacesAndNewlines), !runtime.isEmpty {
            let remaining = LocalizedStringResource("\(runtime) left", locale: locale)
            parts.append(cardRuntimeIsRemaining ? String(localized: remaining) : runtime) // l10n:content — final card caption/accessibility string in the view's locale
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Library-image candidates for bounded card prefetch. Display resolution
    /// may use additional fallbacks after these preferred candidates fail.
    func artworkCandidates(
        for style: PosterCardView.Style,
        artworkPolicy: CardArtworkPolicy = .standard,
        policy: ArtworkPresentationPolicy = .init()
    ) -> [URL] {
        if artworkPolicy == .extra || isPersonalVideo {
            return artworkPolicy.references(for: self, style: style, policy: policy).compactMap {
                if case .remote(let url) = $0 { return url }
                return nil
            }
        }
        switch style {
        case .poster:
            // A poster grid always wants the vertical show/movie poster. For an
            // episode that means the *series* poster, never the episode's own
            // 16:9 still (which would render as a wide card).
            if kind == .episode {
                return [seriesPosterURL, posterURL, fallbackArtworkURL].compactMap(libraryArtworkURL)
            }
            return [posterURL, fallbackArtworkURL].compactMap(libraryArtworkURL)
        case .landscape:
            if kind == .episode {
                // Keep speculative prefetch on the episode's own images. Its
                // display ladder may use show artwork only as a late fallback.
                return [posterURL, backdropURL].compactMap(libraryArtworkURL)
            }
            return artworkPolicy.references(for: self, style: style, policy: policy).compactMap {
                if case .remote(let url) = $0 { return url }
                return nil
            }
        }
    }
}


public extension PosterCardView {
    /// The wide pictures a landscape card for `item` leads with, best first: what
    /// it will most likely show. A surface drawing the same title's backdrop
    /// beside the card uses this to avoid showing the one picture twice.
    static func leadingLandscapeArtwork(
        for item: MediaItem,
        showsSeriesArtwork: Bool,
        policy: CardArtworkPolicy = .standard,
        presentationPolicy: ArtworkPresentationPolicy
    ) -> [ArtworkReference] {
        guard showsSeriesArtwork else {
            return policy.references(for: item, style: .landscape, policy: presentationPolicy)
        }
        let ladder = item.kind == .episode
            ? item.seriesArtworkReferences(prefersPortrait: false)
            : policy.references(for: item, style: .landscape, prefersLandscapeKeyArt: false, policy: presentationPolicy)
        guard !item.isPersonalVideo, presentationPolicy.prefersTextlessArtwork else { return ladder }
        return PosterCardPresentation.preferringTextless(
            TextlessBackdropStore.shared.backdrop(for: item),
            over: ladder
        )
    }
}
#endif
