#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import MetadataKit

public struct WatchlistRemovalOverlay: View {
    public init() {}

    static var status: LocalizedStringResource {
        LocalizedStringResource(
            "watchlist.status.removing", defaultValue: "Removing…",
            comment: "Status shown over dimmed artwork while a title is being removed from the Watchlist."
        )
    }

    public var body: some View {
        ZStack {
            Color.black.opacity(0.76)
            VStack(spacing: 10) {
                ProgressView().controlSize(.large).tint(.white)
                Text(Self.status)
                .font(.headline.weight(.semibold))
                .foregroundStyle(.white)
            }
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

extension EnvironmentValues {
    @Entry var mediaPosterFocus: ((Bool) -> Void)?
}

public struct PosterCardView: View {
    public enum Style: Sendable { case poster, landscape }

    private let item: MediaItem
    private let style: Style
    private let artworkPolicy: CardArtworkPolicy
    private let spoilerSettings: SpoilerSettings
    private let showsSeriesArtwork: Bool
    private let textlessBackdropStore: TextlessBackdropStore
    private var textlessKey: String?
    private var textlessResolutionIdentity: String?
    private let enablesAsyncArtworkFallback: Bool
    private let reservesSubtitleSpace: Bool
    private let captionSubtitle: LocalizedStringResource?
    private let compactCaptionSubtitle: CompactCardSubtitle?
    private let accessibilitySubtitle: LocalizedStringResource?
    private var statusCueText: Text?
    private var libraryMark: MediaLibraryMark?
    private let playsOnSelect: Bool
    private let showsResumeChipOverride: Bool
    private let downloadState: MediaDownloadBadgeState?
    private let showsActionsMenu: Bool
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
    @Environment(\.plozzCardCaptionIsShowcase) private var isShowcase
    #endif
    @State private var artworkAlreadyCarriesTitle = false
    @State private var resolvedLogoArtworkIdentity: String?
    #if os(tvOS)
    @State private var nativeArtworkDimming = ContinueWatchingCardShape.artworkDim(logo: nil, background: nil)
    #endif
    @State private var settledTextlessIdentity: String?
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzArtworkSourceReady) private var artworkSourceReady
    @Environment(\.locale) private var locale
    @Environment(\.plozzShowsLibraryStatusText) private var showsLibraryStatusText
    @Environment(\.plozzSeerConnected) private var seerConnected
    @Environment(\.plozzShowsUnwatchedEpisodeCount) private var showsUnwatchedEpisodeCount
    @Environment(\.plozzShowsProgressBars) private var showsProgressBars
    @Environment(\.plozzCardStyle) private var cardStyle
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

    private var hideThumbnail: Bool {
        !showsSeriesArtwork && spoilerSettings.shouldHideThumbnail(for: item)
    }

    private var hidesPlaybackStatus: Bool {
        hideThumbnail || presentationArtworkPolicy.area == .continueWatching || libraryMark == .notInLibrary
    }

    private var showsSpoilerSafePoster: Bool {
        hideThumbnail && style == .poster && item.kind == .episode
    }
    private var hideText: Bool { spoilerSettings.shouldHideText(for: item) }

    private var surfaceFocused: Bool { isFocused && focusStyle.drawsFocusOutline }

    private var cardAccessibilityTitle: String? {
        #if os(tvOS)
        nativePosterTitle.resolve(locale: locale)
        #else
        nil
        #endif
    }

    private var cardAccessibilityValue: String? {
        guard var label = libraryMark?.accessibilityLabel else { return cardAccessibilitySubtitle }
        label.locale = locale
        let status = String(localized: label) // l10n:content — native poster accessibility boundary
        return [cardAccessibilitySubtitle, status].compactMap { $0 }.joined(separator: ", ")
    }

    private var cardAccessibilitySubtitle: String? {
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
        var card = self
        if showsLibraryStatusText, statusCueText == nil, artworkOnlyConfiguration == nil {
            card.libraryMark = MediaPlaybackIndicatorState(item).visibleLibraryMark(
                hidesStatus: hidesPlaybackStatus, seerConnected: seerConnected
            )
            if card.libraryMark == .notInLibrary {
                card.statusCueText = Text(MediaLibraryMark.notInLibrary.accessibilityLabel)
            }
        }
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
        if item.kind == .folder { return .folder }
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
        let title = nativePosterTitle
        let subtitle = cardAccessibilityValue
        let indicators = nativePlaybackIndicators
        let hasBottomChrome = indicators.hasBottomChrome(showsProgressBars: showsProgressBars)
        return VStack(spacing: metrics.nativePosterCaptionSpacing) {
            FallbackAsyncImage(
                references: nativeArtworkReady ? nativePosterReferences : [],
                prefersPrimaryReference: preferredSeriesArtwork != nil || prefersLandscapeKeyArtReference,
                maxAspectRatio: posterAspectGuard,
                variant: artworkVariant,
                previewVariant: style == .poster ? .posterPreview : nil,
                artworkPolicy: cardArtworkPresentationPolicy,
                asyncFallbackURL: nativeArtworkReady ? nativePosterFallback : nil,
                onResolveReference: { reference in
                    guard usesLogoArtwork else { return }
                    artworkAlreadyCarriesTitle = reference.map(titleBearingArtwork.contains) ?? false
                    resolvedLogoArtworkIdentity = reference == nil ? nil : seriesSource.identity
                },
                // A library without artwork has empty references both before and
                // after loading, so readiness must independently restart the
                // metadata fallback.
                pinIdentity: refreshedPin(usesLogoArtwork ? seriesSource.pinIdentity : artworkPolicy.pinIdentity(for: item))
                    + (nativeUsesProtectedArtwork ? "|protected" : "")
                    + (nativeArtworkReady ? "" : "|pending-textless"),
                content: { _ in Color.clear },
                placeholder: { Color.clear }
            )
            .resolvedBitmap { image, identity in
                let missing = unavailable(image, identity)
                let needsOverlay = !isShowcase || missing || usesLogoArtwork || showsResumeChip
                    || isPendingRemoval || statusCueText != nil || hasBottomChrome
                NativeTVPoster(
                    image: image,
                    artworkIdentity: identity,
                    revealSubject: item.stablePresentationID,
                    preservesArtworkTransparency: item.kind == .folder && image != nil,
                    treatment: nativePosterTreatment,
                    aspectRatio: borderlessAspectRatio,
                    fallbackWidth: size.width,
                    title: title,
                    subtitle: subtitle,
                    overlay: needsOverlay ? AnyView(nativePosterOverlay(hasArtwork: image != nil, unavailable: missing)) : nil,
                    needsLiveOverlay: needsOverlay,
                    indicators: hidesPlaybackStatus ? nil : .media(indicators.statusOnly),
                    artworkBackground: NativePosterArtworkBackground(
                        dimming: usesLogoArtwork && !suppressesSeriesLogo ? nativeArtworkDimming : 0,
                        scrim: showsResumeChip ? resumeChipOverlay.artworkScrim
                            : hasBottomChrome ? MediaArtworkChromeScrim(top: false, bottom: true) : nil
                    ),
                    overlayContentToken: needsOverlay ? nativeOverlayContentToken(unavailable: missing) : nil,
                    focus: $isFocused,
                    source: detailTransitionSource,
                    action: selectCard
                )
                .modifier(PosterFocusBinding(focus: $isFocused))
                .frame(maxWidth: .infinity)
            }
            if showsCaption {
                PosterFocusReader(focus: $isFocused) { focused in
                    SystemPosterCaption(
                        title: title, subtitle: subtitleText,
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
        let placeholderFocused: Bool
    }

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

    private struct PosterFocusBinding: ViewModifier {
        let focus: PlozzCardFocus.Binding
        @Environment(\.mediaPosterFocus) private var report

        func body(content: Content) -> some View {
            if report == nil {
                content.focused(focus.focusState)
            } else {
                content
            }
        }
    }

    private struct NativeChromeFocus: ViewModifier {
        let focus: PlozzCardFocus.Binding

        func body(content: Content) -> some View {
            content.plozzChromeFocused(focus.isFocused)
        }
    }

    private func nativePosterOverlay(hasArtwork: Bool, unavailable: Bool) -> some View {
        nativePosterIndicators(hasArtwork: hasArtwork, unavailable: unavailable)
            .modifier(NativeChromeFocus(focus: $isFocused))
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
            accessibilityLabel: libraryMark == nil ? nil : cardAccessibilityTitle,
            accessibilityValue: cardAccessibilityValue, action: selectCard)
        // A drawing group rasterizes only the layout bounds, clipping the borderless card's
        // focus halo and lift.
        .compositingGroup()
        .plozzCardFocusTransition(isFocused: isFocused)
    }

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

    private var borderlessCaptionSpacing: CGFloat {
        let base: CGFloat
        switch style {
        case .poster: base = metrics.posterCaptionTopSpacing
        case .landscape: base = metrics.landscapeCaptionTopSpacing
        }
        return base + captionPush
    }

    private var captionPush: CGFloat {
        metrics.focusCaptionPush(for: focusStyle)
    }

    private var borderlessCaptionInset: CGFloat {
        if let captionHorizontalInset { return captionHorizontalInset }
        switch style {
        case .poster: return metrics.posterCaptionHorizontalInset
        case .landscape: return metrics.landscapeCaptionHorizontalInset
        }
    }

    private var captionTitleFontSize: CGFloat { style == .poster ? metrics.posterTitleFontSize : metrics.cardTitleFontSize }
    private var captionSubtitleFontSize: CGFloat { style == .poster ? metrics.posterSubtitleFontSize : metrics.cardSubtitleFontSize }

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

    private var borderlessProgressInset: CGFloat {
        max(borderlessCornerRadius - metrics.progressBarHeight / 2, 12)
    }

    private var borderlessBadgeInset: CGFloat {
        max(borderlessCornerRadius - metrics.watchedBadgeSize / 2, 8)
    }

    private var borderlessAspectRatio: CGFloat {
        switch style {
        case .poster: return showsSeriesArtwork ? playbackDetails.cardAspectRatio : 2.0 / 3.0
        case .landscape: return showsSeriesArtwork
            ? ContinueWatchingCardShape.aspectRatio
            : 16.0 / 9.0
        }
    }

    private var borderlessFocusScale: CGFloat {
        PlozzTheme.Metrics.mediumFocusedCardScale
    }

    // MARK: Text

    private var primaryText: Text {
        item.posterCaptionText(spoilerSettings: spoilerSettings)
    }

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

    private func refreshedPin(_ identity: String) -> String {
        guard let revision = RefreshedArtwork.shared.revision(for: item.stablePresentationID) else { return identity }
        return "\(identity)|refresh:\(revision)"
    }

    private var placeholderTitle: Text? {
        guard captionsHidden else { return nil }
        return showsSeriesArtwork && style == .landscape ? seriesDisplayTitle : primaryText
    }

    private var chipCarriesEpisode: Bool { captionsHidden }

    private var showsResumeChip: Bool {
        (playsOnSelect || showsResumeChipOverride)
            && !usesProgressOnly
            && !hideThumbnail
            && (item.cardRuntimeText != nil
                || item.resumeProgressFraction != nil
                || downloadState != nil
                || showsActionsMenu
                // A share can supply a resume position before it knows the
                // duration, so neither runtime nor a progress fraction is required
                // to resume.
                || item.resumePosition != nil
                || ((showsSeriesArtwork || captionsHidden) && item.seasonEpisodeLabel != nil))
    }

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
            detailText: chipCarriesEpisode ? item.seasonEpisodeLabel : nil,
            showsPlayGlyphWhenIdle: showsSeriesArtwork,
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
            placeholderArtwork
        } else if hideThumbnail {
            switch spoilerSettings.mode {
            case .blur:
                realArtwork
            case .placeholder:
                placeholderArtwork
            }
        } else if artworkReferences.isEmpty && asyncArtworkFallback == nil {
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
            // Empty artwork lists still need item-specific keys or every posterless
            // card can inherit the first title's fallback image.
            pinIdentity: refreshedPin(artworkPolicy.pinIdentity(for: item)),
            content: { image in
                Group {
                    if item.kind == .folder {
                        FolderCoverImage(image, cornerRadius: artworkOnlyConfiguration?.cornerRadius ?? transitionArtworkCornerRadius)
                    } else {
                        image.resizable()
                            .aspectRatio(contentMode: PosterCardPresentation.fitsArtwork(for: item) ? .fit : .fill)
                    }
                }
                .blur(radius: hideThumbnail && spoilerSettings.mode == .blur ? 28 : 0)
            },
            placeholder: {
                if PosterCardPresentation.usesFolderArtwork(for: item.kind) {
                    folderPlaceholderArtwork
                } else {
                    neutralPlaceholder
                }
            }
        )
        .showingPlaceholderWhileLoading(item.kind == .folder)
        .revealingVisiblePoster()
    }

    private var artworkVariant: ArtworkImageVariant {
        switch style {
        case .poster: return .posterCard
        case .landscape: return .landscapeCard
        }
    }

    var asyncArtworkFallback: (@Sendable () async -> URL?)? {
        guard enablesAsyncArtworkFallback else { return nil }
        return artworkPolicy.limitedArtworkFallback(
            for: item, style: style, policy: presentationArtworkPolicy
        )
    }

    /// Scope child IDs before changing an episode into a series item, or metadata providers can
    /// mistake the episode ID for a series ID.
    static func seriesArtworkItem(for episode: MediaItem) -> MediaItem {
        ArtworkRouter.seriesArtworkItem(for: episode)
    }

    private var posterAspectGuard: CGFloat? {
        PosterCardPresentation.maximumAspectRatio(for: item, style: style)
    }

    /// Jellyfin's episode `posterURL` and `backdropURL` can contain the episode still. Use only
    /// series-scoped sources for spoiler placeholders.
    private var placeholderArtwork: some View {
        FallbackAsyncImage(
            references: placeholderArtworkReferences,
            maxAspectRatio: posterAspectGuard,
            variant: artworkVariant,
            asyncFallbackURL: placeholderArtworkFallback,
            pinIdentity: refreshedPin(artworkPolicy.pinIdentity(for: item))
        ) {
            neutralPlaceholder
        }
        .revealingVisiblePoster()
    }

    private var placeholderArtworkReferences: [ArtworkReference] {
        item.protectedSeriesArtworkReferences(prefersPortrait: style == .poster)
    }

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

    private var neutralPlaceholder: some View {
        let radius = cardStyle == .framed
            ? (style == .poster ? metrics.posterArtworkCornerRadius : metrics.landscapeArtworkCornerRadius)
            : borderlessCornerRadius
        return MediaArtworkPlaceholder(
            tint: subtitleColor, symbol: .init(for: item), cornerRadius: artworkOnlyConfiguration?.cornerRadius ?? radius,
            cornerStyle: artworkOnlyConfiguration?.cornerStyle ?? .continuous,
            title: placeholderTitle, titleColor: titleColor,
            titleFont: .system(size: metrics.cardTitleFontSize, weight: .semibold)
        )
    }

    // MARK: Series-identified artwork (Continue Watching)

    private var seriesArtwork: some View {
        Group {
            if textlessAnswerReady {
                seriesArtworkPicture
            } else {
                palette.fill
            }
        }
        .task(id: textlessResolutionIdentity) { await prepareTextlessArtwork() }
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

    private static let textlessAnswerDeadlineNanoseconds: UInt64 = 3_000_000_000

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
            pinIdentity: refreshedPin(seriesSource.pinIdentity),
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
                .lineLimit(libraryMark == .notInLibrary ? 2 : 1)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(libraryMark == .notInLibrary ? 0.8 : 1)
                .padding(.horizontal, metrics.cardStatusCueHorizontalPadding)
                .padding(.vertical, metrics.cardStatusCueVerticalPadding)
                .background(.black.opacity(0.72), in: Capsule(style: .continuous))
                .padding(inset)
                .accessibilityLabel(statusCueText)
        }
    }

}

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
                        .font(PlozzTypography.font(size: max(17, width * 0.092), weight: .bold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .shadow(color: .black.opacity(0.65), radius: 6, y: 2)
                        .padding(.horizontal, width * 0.08)
                }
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

    static func preservesContainerArtwork(for kind: MediaItemKind) -> Bool {
        kind == .collection || kind == .playlist || kind == .folder
    }

    static func titleBearingArtwork(for item: MediaItem) -> Set<ArtworkReference> {
        item.titleBearingArtwork
    }

    static func continueWatchingPrimaryReference(
        for item: MediaItem, policy: ArtworkPresentationPolicy, textlessBackdrop: URL?
    ) -> ArtworkReference? {
        guard policy.prefersTextlessArtwork else { return nil }
        if let textlessBackdrop { return .remote(textlessBackdrop) }
        guard policy.settings.preference(in: .continueWatching) == .recommended else { return nil }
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

    static func preferringTextless(
        _ textless: URL?,
        over ladder: [ArtworkReference]
    ) -> [ArtworkReference] {
        guard let textless else { return ladder }
        let clean = ArtworkReference.remote(textless)
        return [clean] + ladder.filter { $0 != clean }
    }


    enum SeriesArtworkTitleSource: Equatable {
        case seriesTitle
        case ownTitle
        case maskedEpisode
    }

    /// An episode without `parentTitle` has no safe show name. Falling back to its own title
    /// can reveal a spoiler.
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
        MediaPlaybackIndicatorPresentation.showsWatchStatus(for: kind)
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

struct FolderPlaceholderArtwork: View {
    @Environment(\.plozzMetrics) private var metrics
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
                titleFont: .system(size: metrics.cardTitleFontSize, weight: .semibold),
                symbol: Image(systemName: MediaArtworkPlaceholder.Symbol.folder.rawValue)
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

public extension View {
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
            if kind == .episode {
                return [seriesPosterURL, posterURL, fallbackArtworkURL].compactMap(libraryArtworkURL)
            }
            return [posterURL, fallbackArtworkURL].compactMap(libraryArtworkURL)
        case .landscape:
            if kind == .episode {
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
