#if os(iOS)
import AVFoundation
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import HeroUI
import MediaDownloads
import MetadataKit
import Observation
import SwiftUI
import UIKit

/// Portrait selection is independent of when the separate title logo resolves.
enum PlozziOSHeroArtworkFallback {
    static func detailIdentity(_ presentation: HeroPresentation, style: HeroArtworkStyle) -> String {
        cacheIdentity("detail:\(presentation.artworkIdentity)", style: style)
    }

    static func cacheIdentity(_ identity: String, style: HeroArtworkStyle) -> String {
        style == .compactPortrait ? "\(identity)|portrait-hero-v1" : identity
    }

    static func resolve(
        for item: MediaItem,
        style: HeroArtworkStyle,
        surfaceRole: HeroTrailerSurfaceRole,
        language: String = Locale.current.identifier,
        router: ArtworkRouter = .shared
    ) async -> URL? {
        await MediaArtworkSource.heroFallback(
            for: item, placement: surfaceRole == .home ? .homeHero : .detailBackdrop,
            prefersPortrait: style == .compactPortrait, language: language, router: router
        )?()
    }

    static func placements(
        surfaceRole: HeroTrailerSurfaceRole
    ) -> [ArtworkPlacement] {
        let backdrop: ArtworkPlacement = surfaceRole == .home ? .homeHero : .detailBackdrop
        return [backdrop, .poster]
    }
}

struct PlozziOSDetailArtworkRevisit: Equatable {
    let scope: String
    let language: String
    let style: HeroArtworkStyle
    let policy: ArtworkPresentationPolicy
    private static let limiter = ConcurrencyLimiter(limit: 2)

    @MainActor
    func prepare(for card: MediaItem, snapshots: DetailSnapshotCache, replay: ArtworkBitmapReplay) async {
        let subject: MediaItem
        if (card.kind == .episode || card.kind == .season), !card.isNotInLibraryDiscovery, let seriesID = card.seriesID {
            subject = SeriesEpisodeEntry.seriesSeed(from: card, seriesID: seriesID, sourceAccountID: card.sourceAccountID)
        } else {
            guard card.kind == .movie || card.kind == .series else { return }
            subject = card
        }
        let key = ItemDetailViewModel.snapshotKey(itemID: subject.id, accountID: subject.sourceAccountID, language: language)
        _ = await Self.limiter.runUnlessCancelled { @MainActor in
            guard let item = await snapshots.artworkItem(for: key), !Task.isCancelled,
                  item.id == subject.id, item.sourceAccountID == subject.sourceAccountID,
                  item.kind == subject.kind, item.stablePresentationID == subject.stablePresentationID,
                  !ProviderIDNamespace.allCases.contains(where: {
                      guard let id = subject.providerIDs.providerID($0),
                            let saved = item.providerIDs.providerID($0) else { return false }
                      return id != saved
                  }) else { return }
            let presentation = HeroPresentation(item: item, artworkStyle: style, surface: .detail)
            async let backdrop: Void = replay.preparePreview(
                pinIdentity: PlozziOSHeroArtworkFallback.detailIdentity(presentation, style: style),
                references: presentation.artworkReferences(settings: policy.settings, in: .details),
                policy: policy.forPlacement(presentation.artworkPlacement), prefersLandscape: style == .landscape,
                maxAspectRatio: 3, asyncFallbackURL: {
                    await PlozziOSHeroArtworkFallback.resolve(for: item, style: style, surfaceRole: .detail, language: language)
                }
            )
            await HeroLogoPreloader.prepare(
                references: presentation.logoReferences, fallback: PlozziOSHeroMetadata.tmdbLogoFallback(for: item),
                policy: policy, scope: scope, subject: item.stablePresentationID
            )
            await backdrop
        }
    }
}

enum PlozziOSHeroMetrics {
    static let detailContentTopInset = LandscapeDetailHero.contentTopInset

    /// Whether this hero fills its stage by **mirroring** its own bottom edge
    /// into the space the picture doesn't reach, rather than by cropping the
    /// picture until it does.
    ///
    /// Portrait Home and detail share the same picture/continuation geometry.
    /// Detail information grows below that stage instead of competing with the
    /// title for the artwork's height.
    static func extendsArtwork(
        style: HeroArtworkStyle,
        surfaceRole: HeroTrailerSurfaceRole
    ) -> Bool {
        style == .compactPortrait
    }

    static func height(
        style: HeroArtworkStyle,
        surfaceRole: HeroTrailerSurfaceRole,
        dynamicTypeSize: DynamicTypeSize,
        containerHeight: CGFloat? = nil,
        isRunningOnMac: Bool = false,
        usesVerticalToolbar: Bool = false
    ) -> CGFloat {
        let accessibilityExtra: CGFloat = dynamicTypeSize.isAccessibilitySize
            ? (style == .compactPortrait ? 160 : 140)
            : 0
        if isRunningOnMac, style == .landscape, surfaceRole == .home,
           let containerHeight, containerHeight.isFinite, containerHeight > 0 {
            return DesktopHomeHero.height(in: containerHeight, accessibilityExtra: accessibilityExtra)
        }
        if style == .compactPortrait {
            return HeroStageMetrics.portraitHomeHeight(
                windowHeight: containerHeight,
                fallback: 610,
                accessibilityExtra: accessibilityExtra
            )
        }
        if surfaceRole == .detail {
            return LandscapeDetailHero.height(in: usesVerticalToolbar ? containerHeight : nil,
                                              accessibilityExtra: accessibilityExtra)
        }
        let preferred = 680 + accessibilityExtra
        if usesVerticalToolbar, let containerHeight, containerHeight.isFinite, containerHeight > 0 {
            if surfaceRole == .home {
                return min(preferred, max(1, containerHeight - HeroStageMetrics.minimumPeek))
            }
        }
        return preferred
    }

}

/// The height of the window the hero is standing in, so a portrait Home hero can
/// be sized to the phone (see ``HeroStageMetrics``).
///
/// The **window**, not the safe area: the hero runs full-bleed under the status
/// bar and the peek it leaves is measured against the bottom of the screen, so a
/// height that already had the insets taken out of it would size the hero to the
/// wrong thing — and differently on every phone, which is the problem this is
/// here to solve. `nil` until the window has been measured, which is what makes
/// the fallback in `PlozziOSHeroMetrics.height` reachable.
private struct PlozziOSHeroContainerHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

private struct PlozziOSIsRunningOnMacKey: EnvironmentKey {
    static let defaultValue = ProcessInfo.processInfo.isiOSAppOnMac
}

private struct PlozziOSHeroFitsLandscapeArtworkKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    fileprivate var plozziOSHeroTopReflectionHeight: CGFloat {
        plozziOSUsesVerticalToolbar ? 0 : HeroStageMetrics.topReflectionHeight
    }

    fileprivate var plozziOSHeroFitsLandscapeArtwork: Bool {
        get { self[PlozziOSHeroFitsLandscapeArtworkKey.self] }
        set { self[PlozziOSHeroFitsLandscapeArtworkKey.self] = newValue }
    }

    var plozziOSIsRunningOnMac: Bool {
        get { self[PlozziOSIsRunningOnMacKey.self] }
        set { self[PlozziOSIsRunningOnMacKey.self] = newValue }
    }

    var plozziOSHeroContainerHeight: CGFloat? {
        get { self[PlozziOSHeroContainerHeightKey.self] }
        set { self[PlozziOSHeroContainerHeightKey.self] = newValue }
    }
}

private struct PlozziOSHeroContainerHeightModifier: ViewModifier {
    var enabled: Bool
    /// An ancestor that already knows the stage height (presentation fixtures,
    /// previews) wins, so tests can exercise a specific window size.
    @Environment(\.plozziOSHeroContainerHeight) private var inheritedHeight
    /// Seed the first painted frame from the active screen so a phone never
    /// starts at the 610pt fallback and jumps once the window is measured.
    /// `PlozziOSWindowHeightReader` then corrects this to the window this view
    /// actually lives in (iPad multi-window, rotation, resize).
    @State private var height: CGFloat? = PlozziOSHeroContainerHeightSeed.current

    private var resolvedHeight: CGFloat? { inheritedHeight ?? (enabled ? height : nil) }

    func body(content: Content) -> some View {
        content
            .environment(\.plozziOSHeroContainerHeight, resolvedHeight)
            .background {
                if enabled, inheritedHeight == nil {
                    PlozziOSWindowHeightReader { measured in
                        guard measured > 0, height != measured else { return }
                        height = measured
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}

/// First-frame height guess before the owning window reports. Only the phone
/// needs this (full-screen windows); the reader below replaces it with the
/// owning window's bounds, including a resized iPad window.
enum PlozziOSHeroContainerHeightSeed {
    @MainActor
    static var current: CGFloat? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let height = scene?.screen.bounds.height ?? UIScreen.main.bounds.height
        return height > 0 ? height : nil
    }
}

extension View {
    /// Publishes the window's height to every hero below, so they can size
    /// themselves to the phone. See ``EnvironmentValues/plozziOSHeroContainerHeight``.
    func plozziOSTracksHeroContainerHeight(enabled: Bool = true) -> some View {
        modifier(PlozziOSHeroContainerHeightModifier(enabled: enabled))
    }
}

private struct PlozziOSHeroLogoSizeKey: EnvironmentKey {
    static let defaultValue = HeroLogoSize.default
}

private extension EnvironmentValues {
    var plozziOSHeroLogoSize: HeroLogoSize {
        get { self[PlozziOSHeroLogoSizeKey.self] }
        set { self[PlozziOSHeroLogoSizeKey.self] = newValue }
    }
}

enum PlozziOSPageLayout {
    static func horizontalInset(
        for sizeClass: UserInterfaceSizeClass?, usesDesktopSizing: Bool = false
    ) -> CGFloat {
        PlozziOSMediaRailLayout.pageInset(for: sizeClass, usesDesktopSizing: usesDesktopSizing)
    }

    static func horizontalInset(for style: HeroArtworkStyle) -> CGFloat {
        style == .compactPortrait ? 22 : 36
    }

    static func heroTextMaxWidth(for style: HeroArtworkStyle) -> CGFloat {
        style == .compactPortrait ? 500 : 480
    }

    static func homeTextMaxWidth(
        for style: HeroArtworkStyle, logoSize: HeroLogoSize, isRunningOnMac: Bool = false
    ) -> CGFloat {
        HeroLogoSizing.homeTextWidth(
            for: isRunningOnMac ? .desktop : (style == .compactPortrait ? .compact : .regular),
            logoSize: logoSize, minimumWidth: isRunningOnMac ? 360 : heroTextMaxWidth(for: style)
        )
    }

    /// The hero's title logo, capped so it can never be wider than the column it
    /// sits in. A logo wider than `heroTextMaxWidth` used to overhang the column
    /// and, because the column centres oversized content, drag every row of the
    /// hero left with it — but only for titles whose logo actually reached the
    /// cap, which is why some heroes looked indented and others didn't.
    static func heroLogoMaxWidth(for style: HeroArtworkStyle) -> CGFloat {
        min(style == .compactPortrait ? 330 : 520, heroTextMaxWidth(for: style))
    }

    /// Nominal height budget for the hero wordmark.
    static func heroLogoMaxHeight(for style: HeroArtworkStyle) -> CGFloat {
        style == .compactPortrait ? 95 : 130
    }

    /// The box handed to `HeroLogoArtwork`, with the wordmark's *drawn* width
    /// pinned to the column rather than merely budgeted against it.
    ///
    /// ``heroLogoMaxWidth`` alone did not deliver the cap it describes: `HeroLogoFit`
    /// flexes a wide shape to ``HeroLogoFit/widthFlex`` past its box, so a wide
    /// wordmark still overhung the column and still dragged the hero's rows left.
    /// Pinning holds every logo wide enough to reach the column to the *same* drawn
    /// width, and returns the width it takes as height so no logo shrinks.
    static func heroLogoBox(
        for style: HeroArtworkStyle, size: HeroLogoSize = .default,
        availableWidth: CGFloat = .infinity, isRunningOnMac: Bool = false
    ) -> CGSize {
        HeroLogoSizing.box(
            for: isRunningOnMac ? .desktop : (style == .compactPortrait ? .compact : .regular),
            size: size, availableWidth: availableWidth
        )
    }

    static func heroStageMaxWidth(
        for style: HeroArtworkStyle,
        surfaceRole: HeroTrailerSurfaceRole
    ) -> CGFloat {
        guard style == .landscape else { return 560 }
        return surfaceRole == .detail
            ? .infinity
            : heroTextMaxWidth(for: style)
    }
}

/// The one definition of where Home's hero foreground sits inside the hero
/// stage: width cap, bottom-leading pin, horizontal inset and bottom padding.
///
/// Applied by BOTH the real foreground (`PlozziOSHomeHeroCarousel`) and its
/// loading placeholder (`PlozziOSHomeHeroSkeleton`). It exists because the
/// placeholder originally copied these constants by hand and drifted from the
/// real hero — wrong indent, wrong vertical position. Screen sizes vary, so the
/// two must derive from the same code, not from matching numbers.
struct PlozziOSHeroForegroundPlacement: ViewModifier {
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    let style: HeroArtworkStyle
    var logoSize: HeroLogoSize = .default

    func body(content: Content) -> some View {
        content
            // The column fills its capped width and aligns inside it. Part of the
            // shared placement so the placeholder gets it too.
            .frame(
                maxWidth: .infinity,
                alignment: style == .compactPortrait ? .center : .leading
            )
            // Alignment is not optional here: without it the cap centres anything
            // too wide to fit, so an oversized child overhangs both edges and
            // moves the column's origin instead of just its own trailing edge.
            .frame(
                maxWidth: PlozziOSPageLayout.homeTextMaxWidth(
                    for: style, logoSize: logoSize, isRunningOnMac: isRunningOnMac
                ),
                alignment: style == .compactPortrait ? .center : .leading
            )
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: style == .compactPortrait ? .bottom : .bottomLeading
            )
            .padding(.horizontal, isRunningOnMac
                ? DesktopMediaRailLayout.pageInset : PlozziOSPageLayout.horizontalInset(for: style))
            .padding(.bottom, isRunningOnMac ? 36 : (style == .compactPortrait ? 30 : 42))
    }
}

extension View {
    /// See ``PlozziOSHeroForegroundPlacement``.
    func plozziOSHeroForegroundPlacement(style: HeroArtworkStyle, logoSize: HeroLogoSize = .default) -> some View {
        modifier(PlozziOSHeroForegroundPlacement(style: style, logoSize: logoSize))
    }
}

@MainActor
@Observable
final class PlozziOSSidebarGeometryModel {
    private(set) var coveredWidth: CGFloat = 0
    private(set) var isVisible = false

    func recordCoveredWidth(_ width: CGFloat) {
        guard width >= 0, width.isFinite, coveredWidth != width else { return }
        coveredWidth = width
    }

    func setVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
    }
}

struct PlozziOSHomeHeroSlide: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(HeroTrailerController.self) private var trailerController
    @Environment(PlozziOSAppModel.self) private var appModel

    let item: MediaItem
    let isSelected: Bool

    var body: some View {
        let style: HeroArtworkStyle = horizontalSizeClass == .compact
            ? .compactPortrait
            : .landscape
        let presentation = HeroPresentation(
            item: item,
            artworkStyle: style,
            surface: .home
        )
        PlozziOSHeroStage(
            item: item,
            presentation: presentation,
            style: style,
            surfaceRole: .home,
            isActive: isSelected,
            showsBackdrop: false,
            showsScrim: false,
            trailerController: trailerController,
            backgroundSettings: appModel.settings.heroBackground,
            trailerResolver: appModel.heroTrailerResolver()
        ) {
            EmptyView()
        }
        .heroArtworkScope()
    }
}

struct PlozziOSHeroRequest {
    enum Readiness { case checking, ready, unavailable, retrySeasons }

    var cta: HeroCTA
    var isRequesting: Bool
    var actingName: String?
    var onRequest: (MediaItem) -> Void
    var requestTitle: LocalizedStringResource = "Request"
    var unavailableStatus: LocalizedStringResource?
    var readiness: Readiness = .ready
    /// The current season summary. The shared Seasons sheet owns per-season actions.
    var seasonAvailability: MediaRequestAvailability? = nil
    /// Home and detail heroes open the same season manager.
    var onOpenSeasonRequests: (() -> Void)? = nil

    var actionReadiness: Readiness {
        guard onOpenSeasonRequests != nil else { return cta == .request ? readiness : .ready }
        if readiness == .ready, seasonAvailability == nil { return .checking }
        return readiness
    }
}

/// The shared Seerr request / download-status CTA for both the Home and detail
/// heroes, driven by the canonical `HeroCTA` (CoreModels) so iOS matches tvOS
/// exactly: a filled "Request" button, a plain "Requested" status while queued,
/// and a live "NN%" + progress bar (reusing `ResumeProgressCapsule`) while
/// actually downloading. Renders nothing for owned/unavailable titles.
struct PlozziOSHeroRequestButton: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    let item: MediaItem
    let request: PlozziOSHeroRequest

    var body: some View {
        if request.actionReadiness == .unavailable {
            EmptyView()
        } else if request.actionReadiness == .checking {
            placeholder
        } else if let onOpenSeasonRequests = request.onOpenSeasonRequests {
            Button(action: onOpenSeasonRequests) {
                if let availability = request.seasonAvailability {
                    PlozziOSSeasonRequestSummaryLabel(
                        presentation: SeasonRequestPresentation(
                            availability: availability,
                            isSubmitting: request.isRequesting
                        )
                    )
                } else {
                    Label("Retry Seasons", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(PlozziOSHeroActionButtonStyle(kind: .primary))
            .accessibilityHint("Choose seasons and review their request status.")
        } else {
            switch request.cta {
            case .request:
                if item.kind == .series {
                    Label("Season Status Unavailable", systemImage: "exclamationmark.circle")
                        .font(.subheadline)
                } else {
                    MediaRequestButton(isSubmitting: request.isRequesting) {
                        request.onRequest(item)
                    } label: { loading in
                        Label {
                            Text(request.requestTitle)
                        } icon: {
                            ActionProgressIcon(systemName: "plus.circle", isLoading: loading)
                        }
                    }
                    .buttonStyle(PlozziOSHeroActionButtonStyle(kind: .primary))
                    .accessibilityLabel(
                        request.actingName.map { Text("Request as \($0)") }
                            ?? Text(request.requestTitle)
                    )
                }
            case .awaitingApproval:
                statusPill {
                    ViewThatFits(in: .horizontal) {
                        Label(request.cta.requestStatusTitle, systemImage: request.cta.requestStatusSystemImage)
                        Label(HeroCTA.requested.requestStatusTitle, systemImage: request.cta.requestStatusSystemImage)
                    }
                    .lineLimit(1)
                }
                .accessibilityLabel(Text(request.cta.requestStatusTitle))
            case .requested, .awaitingRelease:
                statusPill {
                    Label(request.cta.requestStatusTitle, systemImage: request.cta.requestStatusSystemImage)
                }
            case let .downloading(progress):
                statusPill {
                    DownloadProgressButtonLabel(
                        progress: progress,
                        onLight: palette.isLight
                    )
                }
            case .unavailable:
                if let status = request.unavailableStatus {
                    statusPill { Text(status) }
                }
            case .play:
                EmptyView()
            }
        }
    }

    private var placeholder: some View {
        let seasons = request.onOpenSeasonRequests != nil
        let title: LocalizedStringResource = seasons ? "Request Seasons" : request.requestTitle
        return Button {} label: {
            Group {
                if seasons {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle")
                        Text(title)
                    }
                } else {
                    Label(title, systemImage: "plus.circle")
                }
            }
            .hidden()
            .overlay {
                PlayResumeButtonLabel(
                    title: title, progress: nil, remainingText: nil, onLight: colorScheme == .light,
                    spacing: 10, isPlaceholder: true, crossfadesPlaceholder: true
                )
            }
        }
        .buttonStyle(PlozziOSHeroActionButtonStyle(kind: .primary))
        .disabled(true)
        .accessibilityLabel("Loading")
    }

    private func statusPill<Content: View>(
        @ViewBuilder _ label: () -> Content
    ) -> some View {
        Button {} label: { label() }
            .buttonStyle(PlozziOSHeroActionButtonStyle(kind: .secondary))
            .disabled(true)
    }
}

struct PlozziOSSeasonRequestSummaryLabel: View {
    let presentation: SeasonRequestPresentation

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: presentation.systemImage)
            VStack(alignment: .leading, spacing: 1) {
                Text(presentation.title)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = presentation.detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct PlozziOSHeroArtworkSeed {
    let subjectID: String
    let profileID: String
    let policy: ArtworkPresentationPolicy
    let artwork: FirstPaintArtwork?
    private let displayedLogo: DisplayedHeroLogo?

    init?(
        item: MediaItem, displayed: DisplayedHeroArtwork?, displayedLogo: DisplayedHeroLogo? = nil,
        profileID: String,
        policy: ArtworkPresentationPolicy
    ) {
        let artwork = displayed.flatMap { $0.itemID == item.id ? $0.artwork : nil }
        let logo = displayedLogo.flatMap { $0.itemID == item.id ? $0 : nil }
        guard artwork != nil || logo != nil else { return nil }
        subjectID = item.stablePresentationID
        self.profileID = profileID
        self.policy = policy
        self.artwork = artwork
        self.displayedLogo = logo
    }

    func logo(for item: MediaItem, profileID: String) -> DisplayedHeroLogo? {
        guard subjectID == item.stablePresentationID, self.profileID == profileID else { return nil }
        return displayedLogo
    }

    func image(
        for item: MediaItem, profileID: String, policy: ArtworkPresentationPolicy,
        style: HeroArtworkStyle
    ) -> UIImage? {
        guard let artwork, subjectID == item.stablePresentationID,
              self.profileID == profileID,
              self.policy.metadataSettings.artworkPolicyIdentity == policy.metadataSettings.artworkPolicyIdentity,
              self.policy.settings.preference(in: self.policy.area) == policy.settings.preference(in: policy.area),
              self.policy.logoLanguage == policy.logoLanguage,
              style == .compactPortrait || artwork.isLandscape else { return nil }
        return artwork.image
    }
}

struct PlozziOSDetailHeroSection: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(HeroTrailerController.self) private var trailerController
    @Environment(PlozziOSAppModel.self) private var appModel

    let item: MediaItem
    let backdropItem: MediaItem
    /// Artwork the tapped card already had decoded, painted behind the stage until
    /// the full-size backdrop resolves.
    var seedArtwork: UIImage? = nil
    let playableItem: MediaItem?
    var showsPlayPlaceholder: Bool = false
    var onRetryPlaybackInventory: (() -> Void)?
    var isRetryingPlaybackInventory = false
    let sources: [MediaSourceRef]
    /// The air-schedule badge for a series, resolved by the detail page.
    var scheduleLine: LocalizedStringResource? = nil
    let selectedSourceAccountID: String?
    let versions: [MediaVersion]
    let selectedVersionID: String?
    let onSelectSource: (String) -> Void
    let onSelectVersion: (String) -> Void
    var loadVersions: MediaVersionInventoryLoader? = nil
    let actionHandler: any MediaItemActionHandling
    let onPlay: (MediaItem, Bool) -> Void
    var trailerItem: MediaItem?
    var onPlayTrailer: ((MediaItem) -> Void)?
    var heroRequest: PlozziOSHeroRequest?
    /// Forwarded to the action row — see `offersParentNavigation` there.
    var offersParentNavigation: Bool = false
    /// Forwarded to the action row — see `presentsEpisodeStill` there.
    var presentsEpisodeStill: Bool = false
    var pullDistance: CGFloat = 0

    var body: some View {
        let style: HeroArtworkStyle = horizontalSizeClass == .compact
            ? .compactPortrait
            : .landscape
        let presentation = HeroPresentation(
            item: item,
            artworkStyle: style,
            surface: .detail
        )
        let backdropPresentation = HeroPresentation(
            item: backdropItem,
            artworkStyle: style,
            surface: .detail
        )
        PlozziOSHeroStage(
            item: backdropItem,
            presentation: backdropPresentation,
            style: style,
            surfaceRole: .detail,
            seedArtwork: seedArtwork,
            isActive: true,
            // Episode pages retain their own still instead of a show backdrop.
            showsBackdrop: !presentsEpisodeStill,
            textSize: appModel.settings.detailPage.settings.textSize,
            scheduleLine: scheduleLine,
            pullDistance: pullDistance,
            trailerController: trailerController,
            backgroundSettings: appModel.settings.heroBackground,
            trailerResolver: appModel.heroTrailerResolver()
        ) {
            PlozziOSDetailHeroForeground(
                item: item,
                rootItem: backdropItem,
                playableItem: playableItem,
                showsPlayPlaceholder: showsPlayPlaceholder,
                onRetryPlaybackInventory: onRetryPlaybackInventory,
                isRetryingPlaybackInventory: isRetryingPlaybackInventory,
                sources: sources,
                scheduleLine: scheduleLine,
                selectedSourceAccountID: selectedSourceAccountID,
                versions: versions,
                selectedVersionID: selectedVersionID,
                onSelectSource: onSelectSource,
                onSelectVersion: onSelectVersion,
                loadVersions: loadVersions,
                presentation: presentation,
                fallbackPresentation: backdropPresentation,
                style: style,
                actionHandler: actionHandler,
                onPlay: onPlay,
                trailerItem: trailerItem,
                onPlayTrailer: onPlayTrailer,
                heroRequest: heroRequest,
                offersParentNavigation: offersParentNavigation,
                presentsEpisodeStill: presentsEpisodeStill
            )
        }
        .environment(\.plozziOSHeroLogoSize, appModel.settings.detailPage.settings.logoSize)
        .environment(
            \.heroScrimHeightScale,
            appModel.settings.detailPage.settings.textSize.scrimHeightScale(
                logoSize: appModel.settings.detailPage.settings.logoSize,
                descriptionLines: style == .compactPortrait ? 2 : 3
            )
        )
    }
}

struct PlozziOSSeriesLoadingHero: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.themePalette) private var palette
    @Environment(HeroTrailerController.self) private var trailerController
    let item: MediaItem
    let appModel: PlozziOSAppModel

    var body: some View {
        let style: HeroArtworkStyle = horizontalSizeClass == .compact ? .compactPortrait : .landscape
        let series = SeriesEpisodeEntry.seriesSeed(
            from: item, seriesID: item.seriesID ?? item.id, sourceAccountID: item.sourceAccountID
        )
        let presentation = HeroPresentation(item: series, artworkStyle: style, surface: .detail)
        let settings = appModel.settings.detailPage.settings
        ScrollView {
            PlozziOSHeroStage(
                item: series, presentation: presentation, style: style,
                surfaceRole: .detail, isActive: false,
                textSize: settings.textSize,
                trailerController: trailerController,
                backgroundSettings: appModel.settings.heroBackground,
                trailerResolver: appModel.heroTrailerResolver()
            ) {
                PlozziOSHeroMetadata(
                    presentation: presentation, style: style, mode: .detail,
                    usesCompactDetailLayout: style == .compactPortrait,
                    content: style == .compactPortrait ? .information : .all,
                    detailPageSettings: settings, textSize: settings.textSize
                )
                .environment(\.metadataTextScale, settings.textSize.scale)
            }
        }
        .environment(\.plozzArtworkArea, .home)
        .environment(\.plozziOSHeroLogoSize, settings.logoSize)
        .ignoresSafeArea(.container, edges: .top)
        // Simplify-toward-upstream (testing step R4): bffac44 does not paint hero
        // navigation chrome on the loading hero; it hides the toolbar background.
        // Re-prove the fork's chrome here incrementally once the settled flicker
        // is gone on phone AND tester.
        .background(palette.backgroundBase.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading show…")
        .accessibilityIdentifier("series-loading-hero")
    }
}

struct PlozziOSHeroStage<Foreground: View>: View {
    @Environment(\.locale) private var locale
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.plozziOSHeroContainerHeight) private var containerHeight
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled
    @State private var artworkAppearanceID = UUID().uuidString

    let item: MediaItem
    let presentation: HeroPresentation
    let style: HeroArtworkStyle
    let surfaceRole: HeroTrailerSurfaceRole
    /// Already-decoded card artwork to show on the first frame (a card's zoom
    /// transition is already stretching it).
    var seedArtwork: UIImage? = nil
    let isActive: Bool
    var showsBackdrop = true
    var showsScrim = true
    var textSize: HeroTextSize = .default
    /// Compact detail renders the availability badge with its separate title/logo.
    var scheduleLine: LocalizedStringResource? = nil
    /// Overscroll pull (points) from the enclosing scroll view. Stretches the
    /// backdrop just like the Home hero; 0 leaves the hero at rest.
    var pullDistance: CGFloat = 0
    let trailerController: HeroTrailerController
    let backgroundSettings: HeroBackgroundSettingsModel
    let trailerResolver: HeroTrailerResolving
    @ViewBuilder let foreground: () -> Foreground

    /// Whether a trailer should autoplay for THIS surface (home vs detail read
    /// their own setting), and the surface's mute *default* (the session mute
    /// itself lives on the shared controller).
    private var surfaceTrailerEnabled: Bool {
        surfaceRole == .home
            ? backgroundSettings.settings.homeTrailerPlaybackEnabled
            : backgroundSettings.settings.detailTrailerEnabled
    }
    private var surfaceMuteDefault: Bool {
        surfaceRole == .home
            ? backgroundSettings.settings.homeTrailerMuted
            : backgroundSettings.settings.detailTrailerMuted
    }

    private var height: CGFloat {
        PlozziOSHeroMetrics.height(
            style: style,
            surfaceRole: surfaceRole,
            dynamicTypeSize: dynamicTypeSize,
            containerHeight: containerHeight,
            isRunningOnMac: isRunningOnMac,
            usesVerticalToolbar: usesVerticalToolbar
        )
    }

    private var extendsArtwork: Bool {
        PlozziOSHeroMetrics.extendsArtwork(
            style: style,
            surfaceRole: surfaceRole
        )
    }

    private var separatesContent: Bool {
        surfaceRole == .detail && style == .compactPortrait
    }

    var body: some View {
        // Overscroll stretch, mirroring the Home hero: grow the backdrop by the
        // pull distance and pull it up so its top tracks the finger while the
        // bottom stays put. `ancestorScale` keeps the reflection geometry correct.
        // The extra 2pt top over-scan while pulling guarantees the scaled image
        // covers the screen's top edge — without it, subpixel rounding briefly
        // exposes the window background (a white hairline in light mode). The
        // matching shift at the bottom is invisible: it's inside the fade mask.
        let pullScale = 1 + (pullDistance / max(height, 1))
        let pullOffset = max(pullDistance - (pullScale - 1) * height / 2, 0)
            + (pullDistance > 0 ? 2 : 0)
        let artworkItem = item
        let onlineArtworkFallback: @Sendable () async -> URL? = { [style, surfaceRole, language = locale.identifier] in
            await PlozziOSHeroArtworkFallback.resolve(
                for: artworkItem, style: style, surfaceRole: surfaceRole, language: language
            )
        }
        let background = Group {
            if showsBackdrop {
                Group {
                    if surfaceRole == .detail {
                        PlozziOSDetailHeroArtwork(
                            presentation: presentation, style: style, seedArtwork: seedArtwork,
                            asyncFallbackURL: onlineArtworkFallback,
                            sharedResolutionIdentity: artworkAppearanceID
                        ) { artwork in
                            reflectedArtwork(
                                onlineArtworkFallback: onlineArtworkFallback,
                                preparedArtwork: artwork, pullScale: pullScale
                            )
                        }
                        .id(presentation.artworkIdentity)
                    } else {
                        reflectedArtwork(onlineArtworkFallback: onlineArtworkFallback, pullScale: pullScale)
                    }
                }
                .scaleEffect(pullScale, anchor: .center)
                .offset(y: -pullOffset)
            } else {
                Color.clear
            }
        }
        return Group {
            if surfaceRole == .detail && usesVerticalToolbar && (showsBackdrop || style == .landscape) {
                VStack(spacing: 12) {
                    if separatesContent { compactDetailIdentity }
                    foreground()
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PlozziOSPageLayout.horizontalInset(for: style))
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, minHeight: containerHeight ?? height, alignment: .bottom)
                .background(alignment: .top) {
                    background.frame(height: height)
                        .ignoresSafeArea(.container, edges: .horizontal)
                }
            } else if separatesContent {
                VStack(spacing: 0) {
                    if showsBackdrop {
                        compactDetailIdentity
                            .padding(.horizontal, PlozziOSPageLayout.horizontalInset(for: style))
                            .padding(.bottom, 12)
                            .frame(height: height, alignment: .bottom)
                    }
                    foreground()
                        .padding(.horizontal, PlozziOSPageLayout.horizontalInset(for: style))
                        .padding(
                            .top,
                            showsBackdrop ? 12 : 80 + PlozziOSHeroMetrics.detailContentTopInset
                        )
                        .padding(.bottom, 8)
                        .frame(maxWidth: .infinity)
                        .background(gradientEnabled ? Color.clear : palette.backgroundBase)
                }
                .background(alignment: .top) {
                    if showsBackdrop {
                        background.frame(height: height)
                            .ignoresSafeArea(.container, edges: .horizontal)
                    }
                }
            } else {
                ZStack {
                    background
                    foreground()
                        .frame(
                            maxWidth: PlozziOSPageLayout.heroStageMaxWidth(
                                for: style,
                                surfaceRole: surfaceRole
                            )
                        )
                        .frame(
                            maxWidth: .infinity,
                            maxHeight: .infinity,
                            alignment: style == .compactPortrait ? .bottom : .bottomLeading
                        )
                        .padding(.horizontal, PlozziOSPageLayout.horizontalInset(for: style))
                        .padding(.bottom, style == .compactPortrait ? 30 : 42)
                }
                .frame(height: height)
            }
        }
        .task(
            id: PlozziOSHeroPlaybackID(
                itemID: item.id,
                isActive: isActive && !trailerController.isPlaybackSuppressed
                    && (surfaceRole != .home || !trailerController.isFeaturedReserved),
                trailerEnabled: surfaceTrailerEnabled,
                role: surfaceRole
            )
        ) {
            await updateTrailerPlayback()
        }
        .onDisappear(perform: releaseTrailerSurface)
        .heroArtworkSource(id: presentation.itemID, isActive: isActive)
    }

    private var compactDetailIdentity: some View {
        PlozziOSHeroMetadata(
            presentation: presentation, style: style, mode: .detail, scheduleLine: scheduleLine,
            logoFallback: PlozziOSHeroMetadata.tmdbLogoFallback(for: item), content: .identity
        )
        .environment(\.metadataTextScale, textSize.scale)
    }

    private func reflectedArtwork(
        onlineArtworkFallback: @escaping @Sendable () async -> URL?,
        preparedArtwork: PlozziOSPreparedHeroArtwork? = nil,
        pullScale: CGFloat
    ) -> some View {
        PlozziOSReflectedHeroStage(
            height: height,
            ancestorScale: pullScale,
            // Navigation's global x is a transition offset, not sidebar cover.
            ignoresGlobalCover: surfaceRole == .detail || style == .compactPortrait
        ) { _ in
            PlozziOSHeroBackdrop(
                presentation: presentation,
                seedArtwork: seedArtwork,
                preparedArtwork: preparedArtwork,
                asyncFallbackURL: onlineArtworkFallback,
                sharedResolutionIdentity: artworkAppearanceID,
                style: style,
                itemID: item.id,
                height: height,
                showsScrim: showsScrim,
                extendsArtwork: extendsArtwork,
                ignoresHorizontalSafeArea: false,
                surfaceRole: surfaceRole,
                trailerController: trailerController
            )
        } reflection: { reflectionWidth, contentWidth in
            PlozziOSHeroReflection(
                presentation: presentation,
                style: style,
                seedArtwork: seedArtwork,
                preparedArtwork: preparedArtwork,
                asyncFallbackURL: onlineArtworkFallback,
                sharedResolutionIdentity: artworkAppearanceID,
                itemID: item.id,
                artworkPinIdentity: "\(surfaceRole == .home ? "home" : "detail"):\(item.stablePresentationID)",
                width: reflectionWidth,
                contentWidth: contentWidth,
                height: height,
                trailerController: trailerController,
                surfaceRole: surfaceRole
            )
        }
    }

    private func updateTrailerPlayback() async {
        guard !trailerController.isPlaybackSuppressed else { return }
        guard surfaceRole != .home || !trailerController.isFeaturedReserved else { return }
        guard isActive, surfaceTrailerEnabled else {
            if surfaceRole == .home {
                trailerController.stopHero(ifShowing: item.id)
            } else {
                trailerController.stop(ifShowing: item.id)
            }
            return
        }
        if !trailerController.isShowing(item.id) {
            if surfaceRole == .home { trailerController.stopHero() }
            else { trailerController.stop() }
        }
        trailerController.claimSurface(surfaceRole, itemID: item.id)
        if surfaceRole == .detail {
            trailerController.setEndHandler(
                ownerID: detailEndHandlerOwnerID,
                {}
            )
        }
        if trailerController.isShowing(item.id) {
            // Already rolling for this item — keep the live (session) mute; don't
            // reset it to the default.
            if surfaceRole == .detail {
                trailerController.setPaused(false, surfaceRole: .detail)
            }
            if !trailerController.isPlaying {
                await startPreparedAfterLeadIn()
            }
            return
        }
        guard let source = await trailerResolver(item),
              !Task.isCancelled, !trailerController.isPlaybackSuppressed else {
            return
        }
        guard trailerController.prepare(
            itemID: item.id,
            source: source,
            muted: surfaceMuteDefault
        ) else { return }
        trailerController.claimSurface(surfaceRole, itemID: item.id)
        guard (try? await trailerController.waitUntilReady(itemID: item.id)) == true else { return }
        await startPreparedAfterLeadIn()
    }

    private func startPreparedAfterLeadIn() async {
        do {
            try await Task.sleep(
                for: .seconds(HeroTrailerTimeline.leadIn)
            )
        } catch {
            return
        }
        guard !Task.isCancelled,
              !trailerController.isPlaybackSuppressed,
              isActive,
              trailerController.isShowing(item.id) else {
            return
        }
        trailerController.startPrepared()
    }

    private func releaseTrailerSurface() {
        guard !trailerController.isPlaybackSuppressed else { return }
        if surfaceRole == .detail {
            trailerController.clearEndHandler(ownerID: detailEndHandlerOwnerID)
            guard trailerController.isClaimed(by: .detail, itemID: item.id) else { return }
            trailerController.releaseSurface(.detail)
            trailerController.stop(ifShowing: item.id)
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            if !trailerController.isPlaybackSuppressed,
               trailerController.isClaimed(by: .home, itemID: item.id) {
                trailerController.releaseSurface(.home)
                trailerController.stop(ifShowing: item.id)
            }
        }
    }

    private var detailEndHandlerOwnerID: String {
        "ios-detail-\(item.id)"
    }

}

private struct PlozziOSHeroPlaybackID: Equatable {
    let itemID: String
    let isActive: Bool
    let trailerEnabled: Bool
    let role: HeroTrailerSurfaceRole
}

/// A hero's artwork laid into a stage **taller than the picture**, with the
/// shortfall filled by a mirrored continuation of the picture's own bottom edge.
///
/// The same trick a Continue Watching card uses, and deliberately the same
/// geometry (``HeroStageMetrics`` delegating to ``ExtendedArtworkGeometry``)
/// rather than a second implementation of it. The portrait Home hero has to
/// stand about three quarters of the phone tall so its metadata sits low; a hero
/// that simply *filled* that slot would crop 16:9 backdrop art past 3x, and
/// would crop it by a different amount on every phone. Mirroring buys the height
/// back and leaves the picture alone. A 24pt top reflection moves the original
/// artwork below more of the status-bar chrome without growing the stage.
///
/// Only ever mirrors a still. Video cannot be mirrored — one AVPlayer renders in
/// one AVPlayerLayer at a time — so a hero playing a trailer fills the stage with
/// it instead; see ``PlozziOSHeroBackdrop``.
struct PlozziOSExtendedHeroArtwork<Picture: View>: View {
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    /// How far the mirror is drawn up *behind* the picture's bottom edge, so the
    /// two overlap instead of meeting at a line that splits open the moment the
    /// hero is scaled by an overscroll pull. Same reasoning, and same value, as
    /// a Continue Watching card's seam overlap.
    private static var seamOverlap: CGFloat { 2 }
    private static var topBlurLeadIn: CGFloat { 8 }

    let height: CGFloat
    let surfaceRole: HeroTrailerSurfaceRole
    var topBand: CGFloat = HeroStageMetrics.topReflectionHeight
    var keepsMirrorDuringResize = false
    @ViewBuilder let picture: (PlozziOSHeroPictureLayout) -> Picture

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let geometry = HeroStageMetrics.geometry(
                width: width,
                height: height,
                topBand: topBand
            )
            let topHeight = min(max(height, 0), topBand)
            ZStack(alignment: .top) {
                if topHeight > 0 {
                    topMirror(geometry, width: width, height: topHeight)
                        .mask {
                            LinearGradient(
                                colors: [.white.opacity(0.82), .white],
                                startPoint: .top, endPoint: .bottom
                            )
                        }
                        .environment(\.heroArtworkDisplayReporter, nil)
                }
                sizedPicture(geometry)
                    .offset(y: topHeight)
                // An inserted mirror starts at its final offset, ahead of the growing picture.
                // Keep its overlap mounted in the short editor preview so both edges interpolate.
                if geometry.reflectionHeight > 0 || keepsMirrorDuringResize {
                    mirror(geometry, width: width)
                        .environment(\.heroArtworkDisplayReporter, nil)
                        .offset(y: topHeight + geometry.pictureHeight - Self.seamOverlap)
                }
            }
            .overlay(alignment: .top) {
                if surfaceRole == .home || surfaceRole == .detail,
                   topHeight > 0, !reduceTransparency {
                    topReflectionBlur(geometry, width: width, topHeight: topHeight,
                                      radius: topHeight / 6, from: 0, to: 0.55)
                    topReflectionBlur(geometry, width: width, topHeight: topHeight,
                                      radius: topHeight / 2, from: 0.2, to: 1)
                }
            }
            // Flatten the picture and its mirror into one layer before anyone
            // above can fade them.
            //
            // `.opacity()` applies to each overlapping child separately, so a
            // half-faded hero drew the picture at alpha a AND the mirror at
            // alpha a on top of it. Everywhere they overlap — the seam band,
            // deliberately 2pt of it — that composites to 2a - a² instead of a,
            // which is brighter than either neighbour. At rest a is 1 and the
            // sum is also 1, so the seam is perfect; it only lit up mid-swipe,
            // where the outgoing slide is drawn at partial opacity. Grouping
            // makes the fade apply once, to the finished picture.
            .compositingGroup()
            // The primary picture and mirrors share this outer clip. The picture is wider than the
            // stage whenever a side trim is in play, and the mirror overruns the
            // foot; both are cut here rather than each carrying its own
            // rasterisation boundary along the seam.
            .frame(width: width, height: height, alignment: .top)
            .clipped()
        }
        .frame(height: height)
    }

    private func sizedPicture(
        _ geometry: ExtendedArtworkGeometry
    ) -> some View {
        picture(
            PlozziOSHeroPictureLayout(
                width: geometry.renderedWidth,
                height: geometry.pictureHeight
            )
        )
        .frame(width: geometry.renderedWidth, height: geometry.pictureHeight)
    }

    private func topMirror(
        _ geometry: ExtendedArtworkGeometry,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        Color.clear
            .frame(width: width, height: height + Self.seamOverlap)
            .overlay(alignment: .bottom) {
                sizedPicture(geometry)
                    .scaleEffect(x: 1, y: -1)
            }
    }

    private func topReflectionBlur(
        _ geometry: ExtendedArtworkGeometry, width: CGFloat, topHeight: CGFloat,
        radius: CGFloat, from start: CGFloat, to end: CGFloat
    ) -> some View {
        let halo = ceil(radius * 3)
        return Color.clear
            .frame(width: width, height: min(height, topHeight + Self.topBlurLeadIn))
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    topMirror(geometry, width: width, height: topHeight)
                    sizedPicture(geometry).offset(y: topHeight)
                }
            }
            .environment(\.heroArtworkDisplayReporter, nil)
            // Filter just the seam and reflected band, including the blur's sampling margin.
            .padding(halo)
            .clipped()
            .blur(radius: radius)
            .padding(-halo)
            .mask {
                LinearGradient(
                    stops: ArtworkGradientRamp.stops(peak: 1, from: start, to: end),
                    startPoint: .bottom, endPoint: .top
                )
            }
            // Keep the reflection's existing alpha instead of stacking extra opacity.
            .blendMode(.sourceAtop)
    }

    /// The band under the picture: the same image flipped, so its top row is the
    /// picture's last row, then eased away by **alpha** rather than by painting
    /// black over it. A black wash is what a Continue Watching card uses because
    /// it stands on an opaque card; the hero stands on the page, and the page is
    /// white in light mode.
    private func mirror(
        _ geometry: ExtendedArtworkGeometry,
        width: CGFloat
    ) -> some View {
        // No clip of its own. The mask below already bounds the band, and the
        // stage's single outer clip cuts the overrun — a third boundary here sat
        // exactly on the seam, which is the one line that must not have one.
        Color.clear
            .frame(
                width: width,
                height: geometry.reflectionHeight + Self.seamOverlap
            )
            .overlay(alignment: .top) {
                sizedPicture(geometry)
                    .scaleEffect(x: 1, y: -1)
            }
            .mask {
                // Full strength at the seam — a reflection is brightest where it
                // meets what it reflects, and any step there is a hard line
                // across the picture. Barely eased after that, because this is
                // NOT the hero's dissolve: the fade mask is still to come and
                // now begins at this very band, so ramping hard here as well
                // dissolved the image twice over and left the buttons sitting on
                // flat page background instead of on the picture.
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0),
                        .init(color: .white.opacity(0.94), location: 0.45),
                        .init(color: .white.opacity(0.82), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
    }
}

/// The slot ``PlozziOSExtendedHeroArtwork`` is asking a picture to fill.
struct PlozziOSHeroPictureLayout {
    let width: CGFloat
    let height: CGFloat
}

struct PlozziOSHeroArtworkImage: View {
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    @Environment(\.plozziOSHeroFitsLandscapeArtwork) private var fitsLandscapeArtwork
    let image: Image
    let style: HeroArtworkStyle
    var surfaceRole: HeroTrailerSurfaceRole = .home

    var body: some View {
        if isRunningOnMac, style == .landscape, surfaceRole == .home {
            DesktopHomeHero.artwork(image)
        } else if fitsLandscapeArtwork, style == .landscape, surfaceRole == .home {
            ExtendedArtworkFill(image: image, sideCrop: 0)
        } else {
            ArtworkFillImage(image)
        }
    }
}

private struct PlozziOSPreparedHeroArtwork {
    let image: Image?
    let opacity: Double
}

private struct PlozziOSHeroArtworkReveal<Content: View>: View, Animatable {
    var opacity: Double
    @ViewBuilder let content: (Double) -> Content

    var animatableData: Double {
        get { opacity }
        set { opacity = newValue }
    }

    var body: some View {
        ZStack { content(opacity) }
    }
}

extension EnvironmentValues {
    @Entry var plozziOSDetailArtworkReplay: ArtworkBitmapReplay? = nil
}

private struct PlozziOSDetailHeroArtwork<Content: View>: View {
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.plozziOSDetailArtworkReplay) private var replay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frozenReferences: [ArtworkReference]?
    @State private var pageIsVisible = false
    @State private var openedWithoutArtwork = false
    @State private var hasRevealed = false

    let presentation: HeroPresentation
    let style: HeroArtworkStyle
    let seedArtwork: UIImage?
    let asyncFallbackURL: @Sendable () async -> URL?
    let sharedResolutionIdentity: String
    @ViewBuilder let content: (PlozziOSPreparedHeroArtwork) -> Content

    var body: some View {
        // Keep appearance and interpolation outside the resolver's changing source-gate branch.
        PlozziOSHeroArtworkReveal(opacity: hasRevealed ? 1 : 0) { opacity in
            resolvedArtwork(revealOpacity: opacity)
        }
        .plozzOnPageAppearanceChange { visible in
            if pageIsVisible && !visible { hasRevealed = true }
            pageIsVisible = visible
        }
    }

    private func resolvedArtwork(revealOpacity: Double) -> some View {
        let references = presentation.artworkReferences(settings: artworkPolicy.settings, in: artworkPolicy.area)
        return FallbackAsyncImage(
            references: frozenReferences ?? references,
            prefersLandscape: style != .compactPortrait,
            maxAspectRatio: 3,
            variant: .heroBackdrop,
            previewVariant: .heroPreview,
            artworkPolicy: artworkPolicy.forPlacement(presentation.artworkPlacement),
            asyncFallbackURL: asyncFallbackURL,
            onResolveReference: { reference in
                if reference != nil, frozenReferences == nil, !references.isEmpty {
                    frozenReferences = references
                }
            },
            pinIdentity: PlozziOSHeroArtworkFallback.detailIdentity(presentation, style: style),
            sharedResolutionIdentity: PlozziOSHeroArtworkFallback.cacheIdentity(
                sharedResolutionIdentity, style: style
            )
        ) { _ in EmptyView() } placeholder: { EmptyView() }
        .resolvedBitmap(reportingHeroArtwork: presentation.itemID, replay: replay) { resolved, key in
            let image = key == nil ? seedArtwork ?? resolved : resolved ?? seedArtwork
            let needsFade = openedWithoutArtwork && !reduceMotion
            let opacity = needsFade ? revealOpacity : 1
            content(PlozziOSPreparedHeroArtwork(
                image: image.map(Image.init(uiImage:)),
                opacity: image == nil ? 0 : opacity
            ))
                .task(id: image != nil && (!needsFade || pageIsVisible)) {
                    guard image != nil, !hasRevealed, !Task.isCancelled else { return }
                    guard !needsFade || pageIsVisible else { return }
                    withAnimation(needsFade ? .easeOut(duration: 0.35) : nil) {
                        hasRevealed = true
                    }
                }
                .onChange(of: image != nil, initial: true) { _, isReady in
                    if !isReady, !hasRevealed { openedWithoutArtwork = true }
                }
        }
    }
}

private struct PlozziOSHeroBackdrop: View {
    @Environment(\.plozziOSHeroTopReflectionHeight) private var topBand
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy

    let presentation: HeroPresentation
    var seedArtwork: UIImage? = nil
    var preparedArtwork: PlozziOSPreparedHeroArtwork? = nil
    let asyncFallbackURL: (@Sendable () async -> URL?)?
    let sharedResolutionIdentity: String?
    let style: HeroArtworkStyle
    /// The artwork this surface committed to. Metadata enrichment can add a better
    /// reference a second after entry; swapping it re-lays out and re-tints the
    /// hero, which reads as the hero moving/flickering. Freeze the first resolved
    /// set until the subject changes.
    @State private var frozenReferences: [ArtworkReference]?
    let itemID: String
    let height: CGFloat
    let showsScrim: Bool
    var showsTrailer: Bool = true
    var appliesFadeMask: Bool = true
    /// Fill the stage by mirroring the picture's bottom edge instead of cropping
    /// the picture until it fills. See ``PlozziOSExtendedHeroArtwork``.
    var extendsArtwork: Bool = false
    var keepsMirrorDuringResize = false
    let ignoresHorizontalSafeArea: Bool
    let surfaceRole: HeroTrailerSurfaceRole
    let trailerController: HeroTrailerController

    var body: some View {
        ZStack {
            stillArtwork()
                .opacity(preparedArtwork?.opacity ?? 1)
            // A trailer fills the stage; a single AVPlayer can't render in its mirrors.
            trailerLayer

            // Gentle black legibility darkening behind the title (kept true to the
            // image, not a grey wash).
            if showsScrim {
                PlozziOSHeroLegibilityScrim(
                    style: style,
                    extendsArtwork: extendsArtwork
                )
            }
        }
        .frame(height: height)
        // Dissolve the whole stack (image + trailer + scrim) to transparent at the
        // bottom so it melts into the page via ALPHA — the tvOS approach. The
        // image keeps its true colours and gently reveals the page, instead of
        // being painted over with an opaque grey that reads as muddy.
        .mask {
            if appliesFadeMask {
                PlozziOSHeroFadeMask(
                    extendsArtwork: extendsArtwork,
                    protectsCompactDetailText: surfaceRole == .detail && style == .compactPortrait,
                    // Detail is intentionally shorter than Home, so its light-mode
                    // dissolve needs more runway to keep the white handoff subtle.
                    upwardExtension:
                        surfaceRole == .detail && colorScheme == .light ? 0.10 : 0
                )
            } else {
                Rectangle().fill(.white)
            }
        }
        .clipped()
        .ignoresSafeArea(
            edges: ignoresHorizontalSafeArea
                ? [.top, .horizontal]
                : .top
        )
    }

    // Reflect the resolved picture, never the translucent loading fill. Stacking
    // that fill in the reflection overlap draws a horizontal line through it.
    @ViewBuilder
    private func picture(_ image: Image) -> some View {
        let artwork = PlozziOSHeroArtworkImage(image: image, style: style, surfaceRole: surfaceRole)
        if extendsArtwork {
            PlozziOSExtendedHeroArtwork(
                height: height, surfaceRole: surfaceRole, topBand: topBand,
                keepsMirrorDuringResize: keepsMirrorDuringResize
            ) { layout in
                artwork.frame(width: layout.width, height: layout.height).clipped()
            }
        } else {
            artwork
        }
    }

    @ViewBuilder
    private func stillArtwork() -> some View {
        if let preparedArtwork {
            if let image = preparedArtwork.image {
                picture(image)
            } else {
                palette.backgroundBase
            }
        } else {
            backdropImage
        }
    }

    private var currentReferences: [ArtworkReference] {
        presentation.artworkReferences(settings: artworkPolicy.settings, in: artworkPolicy.area)
    }

    /// Never freeze an empty candidate list: the first resolve can come from the
    /// async fallback while the provider item has not supplied its backdrop yet,
    /// and locking `[]` would blank the hero permanently.
    private var activeReferences: [ArtworkReference] {
        if let frozenReferences, !frozenReferences.isEmpty { return frozenReferences }
        return currentReferences
    }

    private var backdropImage: some View {
        FallbackAsyncImage(
            references: activeReferences,
            prefersLandscape: style != .compactPortrait,
            maxAspectRatio: 3,
            variant: .heroBackdrop,
            // Put a real picture up while the 2000px pass decodes, rather
            // than a flat colour. The 768px frame is what warming caches for
            // the whole carousel, so a swipe lands on an image immediately
            // and sharpens, instead of waiting out a full-size download.
            previewVariant: .heroPreview,
            artworkPolicy: artworkPolicy.forPlacement(presentation.artworkPlacement),
            asyncFallbackURL: asyncFallbackURL,
            onResolveReference: { reference in
                if reference != nil, frozenReferences == nil, !currentReferences.isEmpty {
                    frozenReferences = currentReferences
                }
            },
            pinIdentity: PlozziOSHeroArtworkFallback.cacheIdentity(
                "\(surfaceRole == .home ? "home" : "detail"):\(presentation.artworkIdentity)", style: style
            ),
            sharedResolutionIdentity: sharedResolutionIdentity.map {
                PlozziOSHeroArtworkFallback.cacheIdentity($0, style: style)
            }
        ) { image in
            picture(image)
        } placeholder: {
            if let seedArtwork {
                picture(Image(uiImage: seedArtwork))
            } else if surfaceRole == .home {
                palette.fill
            } else {
                palette.backgroundBase
            }
        }
        .showingPlaceholderWhileLoading(seedArtwork != nil)
        .reportingHeroArtwork(id: presentation.itemID)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onChange(of: presentation.itemID) { _, _ in
            frozenReferences = nil
        }
    }

    @ViewBuilder
    private var trailerLayer: some View {
        if showsTrailer, trailerController.showsVideo(on: surfaceRole, itemID: itemID) {
            HeroTrailerVideoLayer(
                controller: trailerController,
                role: surfaceRole
            )
            .transition(.opacity)
        }
    }
}

/// The editor shows the current Home slide, without carousel, playback or action controls.
struct PlozziOSHomeHeroStill: View {
    static func previewHeight(for sizeClass: UserInterfaceSizeClass?) -> CGFloat {
        sizeClass == .compact ? 240 : 280
    }

    let item: MediaItem
    let spoilers: SpoilerSettings
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.usesHomeRailWidth) private var expanding
    @Environment(\.homeHeroMotion) private var motion
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.homeRailToolbarInset) private var toolbarInset
    @Environment(\.plozziOSHeroContainerHeight) private var containerHeight
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @Environment(HeroTrailerController.self) private var trailerController
    @Environment(PlozziOSAppModel.self) private var appModel

    private var subject: MediaItem {
        guard spoilers.shouldHideText(for: item), let seriesID = item.seriesID,
              let title = item.parentTitle, !title.isEmpty else { return item }
        return SeriesEpisodeEntry.seriesSeed(from: item, seriesID: seriesID, sourceAccountID: item.sourceAccountID)
    }

    var body: some View {
        let style: HeroArtworkStyle = sizeClass == .compact ? .compactPortrait : .landscape
        let item = subject
        let presentation = HeroPresentation(item: item, artworkStyle: style, surface: .home)
        let settings = appModel.settings.hero.settings
        let expanded = expanding && motion != nil
        let extendsArtwork = PlozziOSHeroMetrics.extendsArtwork(style: style, surfaceRole: .home)
        let height = expanded ? PlozziOSHeroMetrics.height(
            style: style, surfaceRole: .home, dynamicTypeSize: dynamicTypeSize,
            containerHeight: containerHeight, isRunningOnMac: isRunningOnMac, usesVerticalToolbar: usesVerticalToolbar
        ) : Self.previewHeight(for: sizeClass)
        ZStack {
            if !spoilers.shouldHideThumbnail(for: item) {
                PlozziOSHeroBackdrop(
                    presentation: presentation,
                    asyncFallbackURL: { [item, language = locale.identifier] in
                        await PlozziOSHeroArtworkFallback.resolve(
                            for: item, style: style, surfaceRole: .home, language: language
                        )
                    },
                    sharedResolutionIdentity: nil, style: style, itemID: item.id, height: height,
                    showsScrim: true, showsTrailer: false, appliesFadeMask: false,
                    extendsArtwork: extendsArtwork, keepsMirrorDuringResize: motion != nil,
                    ignoresHorizontalSafeArea: false, surfaceRole: .home, trailerController: trailerController
                )
                .mask {
                    PlozziOSHeroFadeMask(extendsArtwork: extendsArtwork, upwardExtension: 0.20)
                        .background(Color.white.opacity(expanded ? 0 : 1))
                }
                .frame(height: height)
                .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : metrics.borderlessLandscapeCornerRadius))
                .modifier(HomeHeroMatch(part: .artwork))
                .padding(.horizontal, expanded ? -HomeEditCardLayout.previewInset : 0)
                .padding(.trailing, expanded ? -toolbarInset : 0)
                .frame(height: Self.previewHeight(for: sizeClass), alignment: .top)
            }
            PlozziOSHeroMetadata(
                presentation: presentation, style: style, mode: .home,
                maskedSubjectTitle: spoilers.shouldHideText(for: item) ? spoilers.maskedTitle(for: item) : nil,
                logoFallback: PlozziOSHeroMetadata.tmdbLogoFallback(for: item), content: .identity
            )
            .environment(\.plozziOSHeroLogoSize, settings.logoSize)
            .multilineTextAlignment(style == .compactPortrait ? .center : .leading)
            .plozziOSHeroForegroundPlacement(style: style, logoSize: settings.logoSize)
            .padding(.horizontal, expanded ? -HomeEditCardLayout.previewInset : 0)
            .padding(.trailing, expanded ? -toolbarInset : 0)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.previewHeight(for: sizeClass))
        .heroArtworkSource(id: item.id)
        .heroArtworkScope()
    }
}

struct PlozziOSHeroScrim: View {
    @Environment(\.colorScheme) private var colorScheme

    let style: HeroArtworkStyle

    private var tone: Color {
        colorScheme == .dark ? .black : .white
    }

    var body: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .clear, location: 0.25),
                    .init(color: tone.opacity(0.14), location: 0.48),
                    .init(color: tone.opacity(0.58), location: 0.76),
                    .init(color: tone.opacity(0.82), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            if style == .landscape {
                LinearGradient(
                    colors: [tone.opacity(0.62), .clear],
                    startPoint: .leading,
                    endPoint: .center
                )
            }
        }
    }
}

/// The hero's bottom dissolve: opaque keeps the image, clear lets the page
/// background show through.
///
/// This is `HomeHeroBackdrop.easedVerticalFade` from tvOS, stop for stop, with
/// the same mode-dependent start. The previous curve began dissolving at 0.33
/// in BOTH modes, which left the image semi-transparent through its whole middle
/// — in dark mode it blended with the page into a flat grey plateau that then
/// met the rows at a visible edge, instead of tvOS's solid image melting away
/// over the last third. The comment claimed it used "the tvOS start point
/// (~0.33)"; tvOS actually holds full opacity until 0.62 in dark mode.
struct PlozziOSHeroFadeMask: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.plozziOSHeroTopReflectionHeight) private var topBand

    /// Whether this hero fills its stage by mirroring its own bottom edge (see
    /// ``PlozziOSExtendedHeroArtwork``). When it does, the melt is tied to the
    /// mirror line instead of being a fixed fraction: the picture stays whole
    /// right down to where its reflection begins, and the reflection is what
    /// dissolves. That is the difference between an image that quietly gives up
    /// halfway down the screen — leaving the metadata sitting on flat page
    /// background, which is what a fixed 0.62 produced on a hero this tall — and
    /// one that carries all the way behind the buttons and then melts.
    var extendsArtwork: Bool = false
    var protectsCompactDetailText = false
    /// Additional fraction of the hero covered by the bottom-anchored artwork
    /// dissolve. Positive values move only its upper edge farther into the image.
    var upwardExtension: CGFloat = 0

    /// Where the melt begins. Light mode starts higher because a light page
    /// swallows the artwork's edge sooner; dark mode holds the image longer so
    /// it doesn't wash out against the background.
    private var meltStart: CGFloat {
        HeroArtworkFade.start(isLight: colorScheme == .light)
    }

    /// The same idea against the mirror line rather than the whole stage: the
    /// picture is kept whole to the very row where its reflection begins, and
    /// the reflection is what melts into the page. Light mode starts a little
    /// earlier, for the same reason the fixed start does — a pale page swallows
    /// the artwork's edge sooner.
    private var extendedMeltScale: CGFloat {
        colorScheme == .dark ? 1.0 : 0.86
    }

    /// The shortest distance the dissolve is ever given to happen in, plus the
    /// rest of the melt-start rules, live in ``HeroStageMetrics/meltStart(width:height:mirrorScale:floor:)``
    /// so they can be unit-tested — the first version of this computed the start
    /// inline here, where nothing could reach it, and shipped a hard cut on every
    /// narrow phone as a result.
    var body: some View {
        GeometryReader { proxy in
            HeroArtworkFade.gradient(isLight: colorScheme == .light, start: start(in: proxy.size))
        }
    }

    private func start(in size: CGSize) -> CGFloat {
        if protectsCompactDetailText {
            return HeroStageMetrics.compactDetailMeltStart(
                width: size.width,
                height: size.height,
                isLight: colorScheme == .light,
                topBand: topBand
            )
        }
        let baseStart = extendsArtwork
            ? HeroStageMetrics.meltStart(
                width: size.width,
                height: size.height,
                mirrorScale: extendedMeltScale,
                floor: meltStart,
                topBand: topBand
            )
            : meltStart
        return max(0, baseStart - upwardExtension)
    }

}

/// The hero's legibility darkening, delegated to the SHARED
/// ``HeroLegibilityScrim`` so iOS and tvOS render the same shape.
///
/// It used to hand-roll its own gradient, and the shape had drifted badly: the
/// bottom darkening ramped in from 34% and reached 0.66, where the shared
/// vignette stays clear until 58% and only reaches its peak at the very edge.
/// The image was therefore ~0.4-0.6 darkened through its whole middle, which
/// over a light poster produced a flat grey plateau that met the rows at a
/// visible edge instead of melting into them.
///
/// Delegating rather than re-tuning is the point: the two platforms had already
/// drifted twice here (a hardcoded black tone, and this shape), and a shared
/// component is what stops it happening a third time.
struct PlozziOSHeroLegibilityScrim: View {
    @Environment(\.colorScheme) private var colorScheme

    let style: HeroArtworkStyle
    /// Whether the picture now runs all the way down behind the metadata (see
    /// ``PlozziOSHeroFadeMask/extendsArtwork``). It used to fade out around
    /// halfway, so the lower half of the column was reading against flat page
    /// background and barely needed a scrim; with the image still there, the
    /// vignette has to do the job it was always nominally for.
    ///
    /// Only a little deeper, though. The first attempt at this took the peak to
    /// 0.72, which — landing on the same band the fade mask dissolves — turned
    /// the bottom of the hero into a black box with a photograph balanced on top
    /// of it. Legibility here is a collaboration between three things (this, the
    /// mirror's own easing, and the dissolve); any one of them doing the whole
    /// job undoes the effect the other two exist for.
    var extendsArtwork: Bool = false

    var body: some View {
        if style == .landscape {
            HeroLegibilityScrim.landscape(isLight: colorScheme == .light, extendsArtwork: extendsArtwork)
        } else {
            HeroLegibilityScrim(
                tone: colorScheme == .dark ? .black : .white, edgePeak: extendsArtwork ? 0.62 : 0.55,
                edges: [.bottom], sideDarkeningStart: 0.34, bottomFadeTop: 0.20
            )
        }
    }
}

/// The static legibility scrim overlay for the Home carousel. Rendered once over
/// the cross-fading images and carried to the page by the container's dissolve
/// mask, so it never shifts during a swipe.
struct PlozziOSStationaryHeroScrim: View {
    let style: HeroArtworkStyle
    let height: CGFloat
    var extendsArtwork: Bool = false

    var body: some View {
        PlozziOSHeroLegibilityScrim(
            style: style,
            extendsArtwork: extendsArtwork
        )
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PlozziOSHomeWipeBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(HeroTrailerController.self) private var trailerController
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @State private var artworkAppearanceID = UUID().uuidString

    let item: MediaItem
    let style: HeroArtworkStyle
    let height: CGFloat
    let forward: Bool

    var body: some View {
        let presentation = HeroPresentation(
            item: item,
            artworkStyle: style,
            surface: .home
        )
        let artworkItem = item
        let onlineArtworkFallback: @Sendable () async -> URL? = { [style, language = artworkPolicy.artworkLanguage] in
            await PlozziOSHeroArtworkFallback.resolve(
                for: artworkItem, style: style, surfaceRole: .home, language: language
            )
        }
        PlozziOSReflectedHeroStage(height: height, ignoresGlobalCover: style == .compactPortrait) { usableWidth in
            backdrop(
                presentation: presentation,
                onlineArtworkFallback: onlineArtworkFallback,
                sharedResolutionIdentity: artworkAppearanceID,
                width: usableWidth
            )
        } reflection: { reflectionWidth, contentWidth in
            PlozziOSHeroReflection(
                presentation: presentation,
                style: style,
                asyncFallbackURL: onlineArtworkFallback,
                sharedResolutionIdentity: artworkAppearanceID,
                itemID: item.id,
                artworkPinIdentity: "home:\(item.stablePresentationID)",
                width: reflectionWidth,
                contentWidth: contentWidth,
                height: height,
                trailerController: trailerController
            )
        }

    }

    private func backdrop(
        presentation: HeroPresentation,
        onlineArtworkFallback: @escaping @Sendable () async -> URL?,
        sharedResolutionIdentity: String,
        width: CGFloat
    ) -> some View {
        HomeHeroBackdrop(
            references: presentation.artworkReferences(settings: artworkPolicy.settings, in: artworkPolicy.area),
            asyncFallbackURL: onlineArtworkFallback,
            slideID: item.id,
            forward: forward,
            width: width,
            height: height,
            scrimTone: colorScheme == .dark ? .black : .white,
            trailerController: trailerController,
            showsTrailer: trailerController.showsVideo(on: .home, itemID: item.id),
            ignoresHorizontalSafeArea: false,
            scrimOpacity: 0,
            sharedResolutionIdentity: PlozziOSHeroArtworkFallback.cacheIdentity(
                sharedResolutionIdentity, style: style
            ),
            artworkPlacement: presentation.artworkPlacement
        )
        .id(style == .compactPortrait)
    }

}

struct PlozziOSHomeStaticBackdrop: View {
    @Environment(\.locale) private var locale
    @Environment(\.plozziOSHeroTopReflectionHeight) private var topBand
    @Environment(HeroTrailerController.self) private var trailerController
    @State private var artworkAppearanceID = UUID().uuidString

    let item: MediaItem
    let style: HeroArtworkStyle
    let height: CGFloat
    /// Horizontal slide applied to the backdrop CONTENT (inside the reflected
    /// stage, so the stage's own self-alignment isn't disturbed — offsetting the
    /// whole stage makes it re-read its global frame and cancel the move). 0 at
    /// rest, so a settled slide matches the idle backdrop exactly (no snap).
    var contentOffsetX: CGFloat = 0
    /// Suppress the trailer while sliding (image-only) — the trailer resumes on
    /// the idle backdrop once the transition settles.
    var showsTrailer: Bool = true
    /// Transition artwork carries adjacent reflected edge panels. At rest the
    /// sharp center is pixel-identical to the ordinary idle backdrop.
    var usesSlidingArtwork: Bool = false
    /// An outer visual zoom changes `frame(in: .global)` without changing layout.
    /// Pass it through so the reflected stage can recover its pre-zoom position.
    var ancestorScale: CGFloat = 1
    /// Fill the stage by mirroring the picture's bottom edge rather than by
    /// cropping the picture until it fills. See ``PlozziOSExtendedHeroArtwork``.
    var extendsArtwork: Bool = false

    var body: some View {
        let presentation = HeroPresentation(
            item: item,
            artworkStyle: style,
            surface: .home
        )
        let artworkItem = item
        let onlineArtworkFallback: @Sendable () async -> URL? = { [style, language = locale.identifier] in
            await PlozziOSHeroArtworkFallback.resolve(
                for: artworkItem, style: style, surfaceRole: .home, language: language
            )
        }
        PlozziOSReflectedHeroStage(
            height: height,
            ancestorScale: ancestorScale,
            ignoresGlobalCover: style == .compactPortrait
        ) { usableWidth in
            if usesSlidingArtwork {
                slidingArtwork(
                    presentation: presentation,
                    asyncFallbackURL: onlineArtworkFallback,
                    sharedResolutionIdentity: artworkAppearanceID,
                    width: usableWidth
                )
            } else {
                PlozziOSHeroBackdrop(
                    presentation: presentation,
                    asyncFallbackURL: onlineArtworkFallback,
                    sharedResolutionIdentity: artworkAppearanceID,
                    style: style,
                    itemID: item.id,
                    height: height,
                    showsScrim: false,
                    showsTrailer: showsTrailer,
                    appliesFadeMask: false,
                    extendsArtwork: extendsArtwork,
                    ignoresHorizontalSafeArea: false,
                    surfaceRole: .home,
                    trailerController: trailerController
                )
            }
        } reflection: { reflectionWidth, contentWidth in
            PlozziOSHeroReflection(
                presentation: presentation,
                style: style,
                asyncFallbackURL: onlineArtworkFallback,
                sharedResolutionIdentity: artworkAppearanceID,
                itemID: item.id,
                artworkPinIdentity: "home:\(item.stablePresentationID)",
                width: reflectionWidth,
                contentWidth: contentWidth,
                height: height,
                trailerController: trailerController,
                showsTrailer: showsTrailer
            )
        }
    }

    /// The swipe-transition artwork. When the stage is mirror-extended the slide
    /// happens inside the **picture band** and the mirror follows it, so a hero
    /// mid-swipe has the same shape as one at rest — the alternative, sliding a
    /// full-height image under a stationary mirror, tears the two apart for the
    /// length of every drag.
    @ViewBuilder
    private func slidingArtwork(
        presentation: HeroPresentation,
        asyncFallbackURL: @escaping @Sendable () async -> URL?,
        sharedResolutionIdentity: String,
        width: CGFloat
    ) -> some View {
        if extendsArtwork {
            PlozziOSExtendedHeroArtwork(height: height, surfaceRole: .home, topBand: topBand) { layout in
                PlozziOSSlidingHeroArtwork(
                    presentation: presentation,
                    style: style,
                    asyncFallbackURL: asyncFallbackURL,
                    sharedResolutionIdentity: sharedResolutionIdentity,
                    width: layout.width,
                    height: layout.height,
                    offsetX: contentOffsetX
                )
            }
        } else {
            PlozziOSSlidingHeroArtwork(
                presentation: presentation,
                style: style,
                asyncFallbackURL: asyncFallbackURL,
                sharedResolutionIdentity: sharedResolutionIdentity,
                width: width,
                height: height,
                offsetX: contentOffsetX
            )
        }
    }
}

private struct PlozziOSSlidingHeroArtwork: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy

    let presentation: HeroPresentation
    let style: HeroArtworkStyle
    let asyncFallbackURL: (@Sendable () async -> URL?)?
    let sharedResolutionIdentity: String?
    let width: CGFloat
    let height: CGFloat
    let offsetX: CGFloat

    var body: some View {
        let artwork = FallbackAsyncImage(
            references: presentation.artworkReferences(settings: artworkPolicy.settings, in: artworkPolicy.area),
            prefersLandscape: style != .compactPortrait,
            maxAspectRatio: 3,
            variant: .heroBackdrop,
            previewVariant: .heroPreview,
            artworkPolicy: artworkPolicy.forPlacement(presentation.artworkPlacement),
            asyncFallbackURL: asyncFallbackURL,
            pinIdentity: PlozziOSHeroArtworkFallback.cacheIdentity("home:\(presentation.artworkIdentity)", style: style),
            sharedResolutionIdentity: sharedResolutionIdentity.map {
                PlozziOSHeroArtworkFallback.cacheIdentity($0, style: style)
            }
        ) { image in
            PlozziOSHeroArtworkImage(image: image, style: style)
        } placeholder: {
            palette.backgroundBase
        }
        HomeHeroMotion.panel(size: .init(width: width, height: height), offset: offsetX) {
            artwork.reportingHeroArtwork(id: presentation.itemID)
        } edge: {
            artwork
        }
        .ignoresSafeArea(edges: .top)
    }
}

private struct PlozziOSHeroReflection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy

    let presentation: HeroPresentation
    let style: HeroArtworkStyle
    var seedArtwork: UIImage? = nil
    var preparedArtwork: PlozziOSPreparedHeroArtwork? = nil
    let asyncFallbackURL: (@Sendable () async -> URL?)?
    let sharedResolutionIdentity: String?
    let itemID: String
    let artworkPinIdentity: String
    let width: CGFloat
    let contentWidth: CGFloat
    let height: CGFloat
    let trailerController: HeroTrailerController
    var surfaceRole: HeroTrailerSurfaceRole = .home
    var showsTrailer = true

    var body: some View {
        ZStack {
            stillArtwork
                .compositingGroup()
                .opacity(preparedArtwork?.opacity ?? 1)

            if showsTrailer, trailerController.showsVideo(on: surfaceRole, itemID: itemID) {
                PlozziOSMirrorVideoLayer(
                    player: trailerController.player
                )
                .frame(width: contentWidth, height: height)
            }

            (colorScheme == .dark ? Color.black : Color.white)
                .opacity(0.22)
        }
        .frame(width: contentWidth, height: height)
        .frame(width: width, alignment: .leading)
        .clipped()
        .scaleEffect(x: -1)
        .blur(radius: 28, opaque: true)
        .mask { PlozziOSHeroFadeMask() }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var stillArtwork: some View {
        if let preparedArtwork {
            if let image = preparedArtwork.image {
                PlozziOSHeroArtworkImage(image: image, style: style, surfaceRole: surfaceRole)
                    .frame(width: contentWidth, height: height)
            } else {
                Color.clear.frame(width: contentWidth, height: height)
            }
        } else {
            FallbackAsyncImage(
                references: presentation.artworkReferences(settings: artworkPolicy.settings, in: artworkPolicy.area),
                prefersLandscape: style != .compactPortrait,
                maxAspectRatio: 3,
                variant: .heroBackdrop,
                previewVariant: .heroPreview,
                artworkPolicy: artworkPolicy.forPlacement(presentation.artworkPlacement),
                asyncFallbackURL: asyncFallbackURL,
                pinIdentity: PlozziOSHeroArtworkFallback.cacheIdentity(artworkPinIdentity, style: style),
                sharedResolutionIdentity: sharedResolutionIdentity.map {
                    PlozziOSHeroArtworkFallback.cacheIdentity($0, style: style)
                }
            ) { image in
                PlozziOSHeroArtworkImage(image: image, style: style, surfaceRole: surfaceRole)
            } placeholder: {
                if let seedArtwork {
                    PlozziOSHeroArtworkImage(
                        image: Image(uiImage: seedArtwork), style: style, surfaceRole: surfaceRole
                    )
                } else {
                    Color.clear
                }
            }
            .showingPlaceholderWhileLoading(seedArtwork != nil)
            .frame(width: contentWidth, height: height)
            }
    }
}

private struct PlozziOSMirrorVideoLayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerView, context: Context) {
        uiView.playerLayer.player = player
    }

    final class PlayerView: UIView {
        override static var layerClass: AnyClass {
            AVPlayerLayer.self
        }

        var playerLayer: AVPlayerLayer {
            layer as! AVPlayerLayer
        }
    }
}

private struct PlozziOSStableHomeHeroMetadata: View {
    let presentation: HeroPresentation
    let displayedArtworkID: String
    let style: HeroArtworkStyle
    let hidesRatings: Bool
    let ratingPreferences: DetailPageSettings
    let scheduleLine: LocalizedStringResource?
    let logoFallback: HeroLogoFallback?
    /// The logo choice locked when the foreground was prepared. A late
    /// enrichment pass must not replace a visible title with a wordmark (or a
    /// wordmark with a different one); that is the clear-text flicker.
    var logoReferencesOverride: [ArtworkReference]? = nil
    var logoFallbackOverride: HeroLogoFallback?? = nil
    let textSize: HeroTextSize
    @State private var descriptionText: String?

    init(
        presentation: HeroPresentation,
        displayedArtworkID: String,
        style: HeroArtworkStyle,
        hidesRatings: Bool,
        ratingPreferences: DetailPageSettings,
        scheduleLine: LocalizedStringResource?,
        logoFallback: HeroLogoFallback?,
        logoReferencesOverride: [ArtworkReference]? = nil,
        logoFallbackOverride: HeroLogoFallback?? = nil,
        textSize: HeroTextSize
    ) {
        self.presentation = presentation
        self.displayedArtworkID = displayedArtworkID
        self.style = style
        self.hidesRatings = hidesRatings
        self.ratingPreferences = ratingPreferences
        self.scheduleLine = scheduleLine
        self.logoFallback = logoFallback
        self.logoReferencesOverride = logoReferencesOverride
        self.logoFallbackOverride = logoFallbackOverride
        self.textSize = textSize
        _descriptionText = State(
            initialValue: HeroContentPolicy.homeDescription(for: presentation)
        )
    }

    var body: some View {
        PlozziOSHeroMetadata(
            presentation: presentation,
            style: style,
            mode: .home,
            displayedArtworkID: displayedArtworkID,
            hidesRatings: hidesRatings,
            scheduleLine: scheduleLine,
            logoFallback: logoFallbackOverride ?? logoFallback,
            logoReferencesOverride: logoReferencesOverride,
            descriptionOverride: .init(text: descriptionText),
            detailPageSettings: ratingPreferences,
            textSize: textSize
        )
        // The carousel fades the entire foreground. Don't pass its animation
        // into the centered rows when a title's metadata changes width.
        .transaction { $0.animation = nil }
    }
}

struct PlozziOSHomeHeroArtworkLink: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(HeroTrailerController.self) private var trailerController
    @Environment(\.heroArtworkDisplayState) private var displayedArtwork
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showsDetail = false
    @State private var seedArtwork: PlozziOSHeroArtworkSeed?

    let item: MediaItem
    let provider: any MediaProvider
    let zoomSource: MediaArtworkZoomSource

    var body: some View {
        Button {
            let style: HeroArtworkStyle = horizontalSizeClass == .compact ? .compactPortrait : .landscape
            let presentation = HeroPresentation(item: item, artworkStyle: style, surface: .home)
            seedArtwork = PlozziOSHeroArtworkSeed(
                item: item, displayed: displayedArtwork?.displayed,
                displayedLogo: displayedArtwork?.displayedLogo,
                profileID: appModel.profiles.activeProfileID,
                policy: artworkPolicy.heroPolicy.forPlacement(presentation.artworkPlacement)
            )
            if appModel.settings.heroBackground.settings.detailTrailerEnabled {
                let selection = DetailOpenEnvironment.initialSourceSelection(
                    for: item,
                    isDiscovery: DetailOpenEnvironment.isDiscovery(
                        item, identitySources: appModel.identityIndex.identitySourcesProvider
                    ),
                    libraryOrigin: nil,
                    identitySources: appModel.identityIndex.identitySourcesProvider,
                    sourceLocality: {
                        appModel.accountsProviders.provider(forAccountID: $0)?.connectionLocality
                    }
                )
                trailerController.handoffToDetail(
                    itemID: item.id, destinationItemID: selection.selected?.itemID ?? item.id
                )
            }
            showsDetail = true
        } label: {
            Color.clear.contentShape(Rectangle())
        }
        .navigationDestination(isPresented: $showsDetail) {
            PlozziOSItemDetailView(
                appModel: appModel,
                provider: provider,
                item: item,
                seerService: appModel.seerService,
                openingArtwork: seedArtwork
            )
            .mediaArtworkZoomDestination(zoomSource)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More Info")
        .accessibilityValue(Text(verbatim: item.title))
        .accessibilityIdentifier("home-hero-artwork-detail")
    }
}

struct PlozziOSHomeHeroForeground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(\.mediaItemActionHandler) private var actionHandler
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    /// The logo/text choice this slide first drew with. Freezing it prevents a
    /// late enrichment logo from swapping a visible title (or a wordmark) for
    /// something else while the viewer is looking at the hero.
    @State private var frozenLogoChoice = false
    @State private var frozenLogoReferences: [ArtworkReference] = []
    @State private var frozenLogoFallback: HeroLogoFallback?

    let item: MediaItem
    let detailItem: MediaItem
    let watchlistItem: MediaItem
    let presentation: HeroPresentation
    let style: HeroArtworkStyle
    let onPlay: (MediaItem) -> Void
    var heroRequest: PlozziOSHeroRequest?
    /// "New episode every Friday" for a returning series, from the shared
    /// `HeroScheduleLines` the tvOS hero already uses.
    var scheduleLine: LocalizedStringResource?
    /// The carousel's schedule store. Passing it (rather than only the resolved
    /// line) lets the reveal gate wait for the *cached* badge, so a returning
    /// series fades in as one piece instead of popping the badge in a second later.
    /// Optional so previews and fixtures can keep constructing the foreground.
    var scheduleLines: HeroScheduleLines? = nil
    /// Test/preview seam for a logo lookup that must stay unresolved. Production
    /// uses the shared TMDb fallback.
    var logoFallbackOverride: HeroLogoFallback? = nil

    var body: some View {
        // Reading the store in the body is what makes a late cache hit re-render
        // this column; the passed line is the fallback for snapshot/fixture input.
        let resolvedScheduleLine = scheduleLines?.line(for: detailItem)
            ?? scheduleLines?.line(for: item)
            ?? scheduleLine
        VStack(
            alignment: style == .compactPortrait ? .center : .leading,
            spacing: 12
        ) {
            PlozziOSStableHomeHeroMetadata(
                presentation: presentation,
                displayedArtworkID: detailItem.id,
                style: style,
                hidesRatings: !appModel.settings.hero.settings.shouldShowRatings(
                    for: item,
                    spoilerSettings: appModel.settings.spoilers.settings
                ),
                ratingPreferences: appModel.settings.hero.effectiveSettings.ratingPreferences,
                scheduleLine: resolvedScheduleLine,
                logoFallback: frozenLogoChoice
                    ? frozenLogoFallback
                    : (logoFallbackOverride ?? PlozziOSHeroMetadata.tmdbLogoFallback(for: item)),
                logoReferencesOverride: frozenLogoChoice ? frozenLogoReferences : nil,
                logoFallbackOverride: frozenLogoChoice ? .some(frozenLogoFallback) : nil,
                textSize: appModel.settings.hero.settings.textSize
            )
            .environment(\.metadataTextScale, appModel.settings.hero.settings.textSize.scale)
            // The artwork link underneath owns navigation for the whole hero,
            // including its logo and metadata, but not the action row.
            .allowsHitTesting(false)

            // Keep the actions on a single row: try the full Play pill first, then
            // shrink its resume trailing (drop "• 58m", then hide the text, keeping
            // the progress bar) so the row fits instead of wrapping. A vertical
            // stack is only the last resort (e.g. very large Dynamic Type).
            ViewThatFits(in: .horizontal) {
                HeroActionRow { actionButtons(resumeTrailingStyle: .full) }
                HeroActionRow { actionButtons(resumeTrailingStyle: .seasonEpisodeOnly) }
                HeroActionRow { actionButtons(resumeTrailingStyle: .hidden) }
                HeroActionRow(stacksVertically: true) {
                    actionButtons(resumeTrailingStyle: .full, wrapsText: true)
                }
            }
            .frame(
                maxWidth: PlozziOSPageLayout.heroTextMaxWidth(for: style),
                alignment: style == .compactPortrait ? .center : .leading
            )
            .controlSize(.large)
        }
        // Width fill / alignment now come from the shared placement modifier.
        .multilineTextAlignment(style == .compactPortrait ? .center : .leading)
        .environment(\.plozziOSHeroLogoSize, appModel.settings.hero.settings.logoSize)
        // The foreground is never hidden behind artwork. The title, description
        // and actions paint on the first frame; `HeroLogoArtwork` crossfades the
        // wordmark over the title when it resolves. Gating the whole column on an
        // optional logo (which may need a network request) made otherwise
        // playable content look unavailable.
        .task(id: foregroundReadinessKey) {
            // Lock the logo/text choice on the first pass. A later enrichment
            // pass can add a clearer logo, but replacing the visible wordmark
            // (or title) after it is on screen reads as a flicker.
            let sources = logoSources
            if !frozenLogoChoice {
                frozenLogoChoice = true
                frozenLogoReferences = sources.references
                frozenLogoFallback = sources.fallback
            }
            // Zero-network: publishes any schedule already on disk for this slide.
            // A genuinely unknown schedule still resolves later on its own.
            await scheduleLines?.loadCached([detailItem, item])
            guard !sources.references.isEmpty || sources.fallback != nil else { return }
            // Warm the memo `HeroLogoArtwork` reads synchronously so a returned-to
            // hero can draw its wordmark on the first frame.
            await HeroLogoPreloader.prepare(
                references: sources.references,
                fallback: sources.fallback,
                policy: artworkPolicy
            )
        }
    }

    private var foregroundReadinessKey: String {
        // Identity, not artwork references. An enrichment pass can hand the same
        // slide a new logo reference after its first reveal; keying on the refs made
        // the returned-to hero look unprepared, so it dropped to transparent, waited
        // for the wordmark again, and faded back in — the "card disappears, then the
        // freeze/reanimate finishes" report. Same title + style is the same slide.
        "\(detailItem.id)#\(style == .compactPortrait)"
    }

    private var logoSources: (references: [ArtworkReference], fallback: HeroLogoFallback?) {
        (presentation.logoReferences, logoFallbackOverride ?? PlozziOSHeroMetadata.tmdbLogoFallback(for: item))
    }

    @ViewBuilder
    private func actionButtons(
        resumeTrailingStyle: PlayResumeButtonLabel.ResumeTrailingStyle,
        wrapsText: Bool = false
    ) -> some View {
        if hasPlayAction {
            Button {
                onPlay(item)
            } label: {
                PlayResumeButtonLabel(
                    title: item.playActionTitle,
                    progress: item.resumeProgressFraction,
                    remainingText: item.resumeRemainingText,
                    seasonEpisodeText: item.opensExternalSource ? nil : seasonEpisodeText,
                    onLight: colorScheme == .dark,
                    spacing: 10,
                    capsuleWidth: 60,
                    resumeTrailingStyle: resumeTrailingStyle,
                    separatesEpisodeText: item.startsWatching,
                    wrapsText: wrapsText,
                    systemImage: item.opensExternalSource ? "arrow.up.forward.app" : "play.fill"
                )
            }
            .buttonStyle(PlozziOSHeroActionButtonStyle(kind: .primary))
            .accessibilityIdentifier("home-hero-play")
            .resumePromptAnchor(id: item.id)
        }

        heroRequestButton

        if let watchlistAction {
            let isWatchlisted = watchlistAction == .removeFromWatchlist
            Button {
                actionHandler?.perform(
                    watchlistAction,
                    on: watchlistItem,
                    context: .none
                )
            } label: {
                Image(
                    systemName: isWatchlisted
                        ? "bookmark.fill"
                        : "bookmark"
                )
                .font(.headline.weight(.semibold))
            }
            .buttonStyle(
                PlozziOSHeroActionButtonStyle(
                    kind: .secondary,
                    circular: true
                )
            )
            .accessibilityLabel(watchlistAction.title)
            .accessibilityValue(
                isWatchlisted ? "In Watchlist" : "Not in Watchlist"
            )
        }
    }

    /// One-tap Seerr request CTA for a discovery movie, matching the detail hero.
    @ViewBuilder
    private var heroRequestButton: some View {
        if let heroRequest {
            PlozziOSHeroRequestButton(item: item, request: heroRequest)
        }
    }

    private var hasPlayAction: Bool {
        !DetailOpenEnvironment.isDiscovery(
            item,
            identitySources:
                appModel.identityIndex.identitySourcesProvider
        )
            && (item.kind == .movie
                || item.kind == .episode
                || item.kind == .video)
    }

    private var seasonEpisodeText: String? {
        guard item.kind == .episode,
              let season = item.seasonNumber,
              let episode = item.episodeNumber else {
            return nil
        }
        return "S\(season) E\(episode)"
    }

    private var watchlistAction: MediaItemAction? {
        actionHandler?.actions(for: watchlistItem, context: .none)
            .first {
                $0 == .addToWatchlist || $0 == .removeFromWatchlist
            }
    }
}

struct PlozziOSDetailHeroForeground: View {
    @Environment(\.personalRatingMenu) private var personalRatingMenu
    @State private var isVersionPickerPresented = false
    @State var sourceMenu = PlaybackSourceMenuState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.discPlaybackDefault) private var discPlaybackDefault
    @Environment(PlozziOSAppModel.self) private var appModel

    let item: MediaItem
    let rootItem: MediaItem
    let playableItem: MediaItem?
    var showsPlayPlaceholder: Bool = false
    var onRetryPlaybackInventory: (() -> Void)?
    var isRetryingPlaybackInventory = false
    let sources: [MediaSourceRef]
    /// The air-schedule badge for a series, resolved by the detail page.
    var scheduleLine: LocalizedStringResource? = nil
    let selectedSourceAccountID: String?
    let versions: [MediaVersion]
    let selectedVersionID: String?
    let onSelectSource: (String) -> Void
    let onSelectVersion: (String) -> Void
    var loadVersions: MediaVersionInventoryLoader? = nil
    let presentation: HeroPresentation
    let fallbackPresentation: HeroPresentation
    let style: HeroArtworkStyle
    let actionHandler: any MediaItemActionHandling
    let onPlay: (MediaItem, Bool) -> Void
    var trailerItem: MediaItem?
    var onPlayTrailer: ((MediaItem) -> Void)?
    var heroRequest: PlozziOSHeroRequest?
    /// Whether this hero fronts an item with a parent page worth returning to —
    /// an episode opened with "Go to Episode", where Back may leave the show
    /// entirely. See `DetailHeroView`.
    var offersParentNavigation: Bool = false
    /// Renders the episode-page hero: the episode's own 16:9 still, inset above
    /// its details, with the show named in a breadcrumb rather than a wordmark.
    /// See `DetailHeroView.presentsEpisodeStill` for the reasoning.
    var presentsEpisodeStill: Bool = false
    @Environment(\.mediaItemNavigator) private var navigator

    private struct ActionEntry: Identifiable {
        let action: MediaItemAction
        let target: MediaItem
        var id: MediaItemAction { action }
    }

    private var actions: [ActionEntry] {
        var seen = Set<MediaItemAction>()
        var entries: [ActionEntry] = []
        // Watched-state actions follow Play; Watchlist remains about the show.
        let actionItem = rootItem.kind == .series ? playableItem ?? item : item
        for target in [actionItem, watchlistSubject, rootItem] {
            for action in actionHandler.actions(for: target, context: .none)
                where offersAction(action) && seen.insert(action).inserted {
                let subject = action == .browseFiles && rootItem.fileBrowserContainerID != nil
                    ? rootItem : target
                entries.append(ActionEntry(action: action, target: subject))
            }
        }
        return entries
    }

    /// The show an episode hero's watchlist gesture acts on.
    ///
    /// ``MediaItem/watchlistSubject`` can only synthesize a bare `id` + `title`
    /// stub, because an episode payload carries the episode's own external ids and
    /// not its show's. On a SERIES page the real, fully-identified show is already
    /// in hand as `rootItem`, so it is used instead — a mutation carrying provider
    /// ids resolves on its own rather than depending on a warm identity index.
    private var watchlistSubject: MediaItem {
        let subject = item.watchlistSubject
        guard subject.id != item.id, subject.id == rootItem.id else { return subject }
        return rootItem
    }

    /// this page can't otherwise reach, and only when something can route it.
    private func offersAction(_ action: MediaItemAction) -> Bool {
        guard !action.isDownload else { return false }
        guard action.isNavigation else { return true }
        if action == .browseFiles { return navigator != nil }
        return offersParentNavigation && !action.navigatesToSelf && navigator != nil
    }

    private func perform(_ entry: ActionEntry) {
        if entry.action.isNavigation {
            if let navigator, let target = entry.target.navigationTarget(for: entry.action) {
                navigator(target)
            }
        } else {
            actionHandler.perform(entry.action, on: entry.target, context: .none)
        }
    }

    private var contextActions: [ActionEntry] {
        let entries = actions
        let parentID = entries.first { $0.action == .goToSeason }?.id
        return entries.filter {
            !$0.action.isPrimaryDetailAction && $0.id != parentID
        }
    }

    private var hasSourceVersionOptions: Bool {
        sources.count > 1 || versions.count > 1
    }

    /// The episode's own 16:9 still, shown above its details on an episode page.
    /// Same artwork chain and spoiler policy as the episode cards.
    private var episodeStill: some View {
        PlozziOSEpisodeStill(item: item, spoilers: appModel.settings.spoilers.settings) {
            MediaArtworkPlaceholder(
                symbol: .init(for: item), cornerRadius: PlozzTheme.Metrics.mediumMediaCornerRadius
            )
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(maxWidth: style == .compactPortrait ? .infinity : 560)
        .clipShape(
            RoundedRectangle(
                cornerRadius: PlozzTheme.Metrics.mediumMediaCornerRadius,
                style: .continuous
            )
        )
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .padding(.bottom, 4)
        .accessibilityHidden(true)
    }

    var body: some View {
        // ViewThatFits evaluates several layouts; resolve authority/status once,
        // not again for every candidate and every derived action getter.
        let entries = actions
        let extras = orderedInlineExtras(from: entries)
        let parentNavigationEntry = entries.first { $0.action == .goToSeason }
        let spoilers = appModel.settings.spoilers.settings
        let hidesText = spoilers.shouldHideText(for: item)
        VStack(
            alignment: style == .compactPortrait ? .center : .leading,
            spacing: 12
        ) {
            if presentsEpisodeStill {
                episodeStill
            }
            PlozziOSHeroMetadata(
                presentation: presentation,
                style: style,
                mode: .detail,
                displayedArtworkID: fallbackPresentation.itemID,
                fallbackPresentation: fallbackPresentation,
                technicalBadgesOverride: HeroContentPolicy.fileBadges(
                    versions: versions, selectedID: selectedVersionID, itemBadges: playableItem?.technicalBadges ?? []
                ),
                hidesRatings: appModel.settings.spoilers.settings
                    .shouldHideRatings(for: item),
                seriesBreadcrumb: presentsEpisodeStill ? item.parentTitle : nil,
                onTapBreadcrumb: parentNavigationEntry.map { entry in
                    { perform(entry) }
                },
                subjectTitle: presentsEpisodeStill && !hidesText ? item.title : nil,
                maskedSubjectTitle: presentsEpisodeStill && hidesText ? spoilers.maskedTitle(for: item) : nil,
                hiddenOverviewMode: hidesText ? spoilers.mode : nil,
                scheduleLine: scheduleLine,
                logoFallback: PlozziOSHeroMetadata.tmdbLogoFallback(for: rootItem),
                usesCompactDetailLayout: style == .compactPortrait,
                content: style == .compactPortrait && !presentsEpisodeStill ? .information : .all,
                detailPageSettings: appModel.settings.detailPage.settings,
                textSize: appModel.settings.detailPage.settings.textSize
            )
            .environment(\.metadataTextScale, appModel.settings.detailPage.settings.textSize.scale)

            // Progressive overflow: try every inline layout from "all buttons
            // inline" down to "everything in the … menu", collapsing ONE action
            // at a time (least-important first). ViewThatFits picks the first
            // candidate that fits the hero's width, so actions only fold into "…"
            // when they'd otherwise wrap — and the same page always lays out the
            // same way for a given width.
            ViewThatFits(in: .horizontal) {
                // Keep icon-only trailer actions inline before folding into overflow.
                ForEach(0...extras.count, id: \.self) { collapseCount in
                    actionRow(
                        actions: entries,
                        collapsing: collapseCount,
                        resume: .full
                    )
                }
                // Every action is already in "…" by here, so the only thing left
                // to give is the Play button's resume detail. Without these the
                // narrowest candidate could still be wider than the hero — a
                // long "Resume S12 E7 • 43m" overflowed the text column and
                // dragged the whole hero off to one side.
                actionRow(
                    actions: entries,
                    collapsing: extras.count,
                    resume: .seasonEpisodeOnly
                )
                actionRow(
                    actions: entries,
                    collapsing: extras.count,
                    resume: .hidden
                )
                stackedActionRows(actions: entries)
            }
            .controlSize(.large)
            .contextMenu { detailContextMenu }
        }
        .frame(
            maxWidth: PlozziOSPageLayout.heroTextMaxWidth(for: style),
            alignment: style == .compactPortrait ? .center : .leading
        )
        .frame(
            maxWidth: .infinity,
            alignment: style == .compactPortrait ? .center : .leading
        )
        .overlay(alignment: .bottomTrailing) {
            if style == .landscape {
                PlozziOSDetailCredits(
                    focused: presentation,
                    root: fallbackPresentation
                )
                .frame(width: 280, alignment: .trailing)
            }
        }
        .multilineTextAlignment(style == .compactPortrait ? .center : .leading)
        .playbackSourceMenu(
            state: sourceMenu, sources: sources, selectedSourceID: selectedSourceAccountID,
            versions: versions, selectedVersionID: selectedVersionID,
            loadVersions: loadVersions,
            onSelectSource: onSelectSource, onSelectVersion: onSelectVersion,
            onPerformAction: performCompactPanelAction
        )
        .plozzSheet(isPresented: $isVersionPickerPresented) {
            MediaVersionPicker(
                versions: versions,
                selectedVersionID: selectedVersion?.id,
                loadVersions: loadVersions,
                onSelect: onSelectVersion
            )
        }
    }

    /// A secondary hero action that can either sit inline as its own button or
    /// fold into the "…" overflow menu. Ordered most-important-first in
    /// `orderedInlineExtras`; the progressive layout collapses from the tail, so
    /// the least-used action is the first to move into "…".
    private enum InlineExtra: Identifiable {
        case primary(ActionEntry)
        case trailer

        var id: String {
            switch self {
            case .primary(let entry): return "media.\(entry.action.rawValue)"
            case .trailer: return "trailer"
            }
        }
    }

    /// Collapsible inline actions in **display** order. Play + Request are
    /// structural and always stay inline, so they're not listed here.
    ///
    /// Display order and fold order are deliberately separate — see `foldRank`.
    /// The trailer reads as part of the play affordance so it sits beside Play,
    /// yet it must survive longest, and those two facts pull in opposite
    /// directions if one list has to express both.
    private func orderedInlineExtras(from actions: [ActionEntry]) -> [InlineExtra] {
        var extras: [InlineExtra] = []
        // Next to Play: on a title you don't have, the trailer and Request are
        // the only two things you can actually do.
        if onPlayTrailer != nil {
            extras.append(.trailer)
        }
        extras.append(contentsOf: actions.filter(\.action.isPrimaryDetailAction).map { InlineExtra.primary($0) })
        // On an episode page the breadcrumb above the title carries this, so it
        // isn't repeated as a button in a row of watch-state actions.
        if !presentsEpisodeStill, let parentNavigationEntry = actions.first(where: { $0.action == .goToSeason }) {
            extras.append(.primary(parentNavigationEntry))
        }
        return extras
    }

    /// Fold priority, lowest folds into "…" first. Navigation goes
    /// before everyday watch-state actions, and the trailer is the last to leave
    /// the row. Its icon-only treatment preserves room for the other actions.
    private func foldRank(_ extra: InlineExtra) -> Int {
        switch extra {
        case .primary(let entry):
            return entry.action.isNavigation ? 1 : 2
        case .trailer: return 3
        }
    }

    /// One candidate row that keeps the highest-priority extras inline and folds
    /// the last `collapseCount` of them into the "…" menu. ViewThatFits chooses the
    /// widest candidate (fewest collapsed) that still fits the hero width.
    private func actionRow(
        actions: [ActionEntry],
        collapsing collapseCount: Int,
        resume: PlayResumeButtonLabel.ResumeTrailingStyle
    ) -> some View {
        let extras = orderedInlineExtras(from: actions)
        // Fold by priority, then render what survives in display order, so the
        // row never reshuffles as it narrows — buttons only disappear.
        let doomed = extras
            .enumerated()
            .sorted {
                let left = foldRank($0.element), right = foldRank($1.element)
                return left == right ? $0.offset < $1.offset : left < right
            }
            .prefix(max(0, collapseCount))
        let doomedOffsets = Set(doomed.map(\.offset))
        let inline = extras.enumerated()
            .filter { !doomedOffsets.contains($0.offset) }
            .map(\.element)
        let collapsed = doomed.map(\.element)
        let menu = menuActions(collapsing: collapsed, from: actions)
        let fileBrowserAction = actions.first { $0.action == .browseFiles }
        let dropAction = dropEntry(in: actions)
        return HeroActionRow(
            alignment: style == .compactPortrait ? .center : .leading
        ) {
            playActionButton(resume: resume)
            heroRequestButton
            ForEach(inline) { extra in
                inlineExtraButton(extra)
            }
            ratingButton
            if hasSourceVersionOptions || !menu.isEmpty || fileBrowserAction != nil || dropAction != nil {
                sourceVersionMenuButton(actions: menu, fileBrowserAction: fileBrowserAction, dropAction: dropAction)
            }
        }
    }

    @ViewBuilder private var ratingButton: some View {
        if let personalRatingMenu {
            personalRatingMenu.buttonStyle(PlozziOSHeroActionButtonStyle(kind: .secondary))
        }
    }

    private func stackedActionRows(actions: [ActionEntry]) -> some View {
        let extras = orderedInlineExtras(from: actions)
        let fileBrowserAction = actions.first { $0.action == .browseFiles }
        let dropAction = dropEntry(in: actions)
        return HeroActionRow(
            stacksVertically: true,
            alignment: style == .compactPortrait ? .center : .leading
        ) {
            playActionButton(wrapsText: true)
            heroRequestButton
            if !extras.isEmpty || personalRatingMenu != nil || hasSourceVersionOptions || fileBrowserAction != nil || dropAction != nil {
                WrappingHStackLayout(alignment: style == .compactPortrait ? .center : .leading) {
                    ForEach(extras) { extra in
                        inlineExtraButton(extra)
                    }
                    ratingButton
                    if hasSourceVersionOptions || fileBrowserAction != nil || dropAction != nil {
                        sourceVersionMenuButton(actions: [], fileBrowserAction: fileBrowserAction, dropAction: dropAction)
                    }
                }
            }
        }
    }

    /// Overflow-menu entries for the collapsed extras, preserving the canonical
    /// menu ordering regardless of which subset
    /// happens to be collapsed at the current width.
    private func menuActions(
        collapsing extras: [InlineExtra], from actions: [ActionEntry]
    ) -> [PlaybackSourceMenuAction] {
        let ids = Set(extras.map(\.id))
        return compactPanelActions(from: actions).filter { ids.contains($0.id) }
    }

    @ViewBuilder
    private func inlineExtraButton(_ extra: InlineExtra) -> some View {
        switch extra {
        case .primary(let entry):
            primaryActionButton(entry)
        case .trailer:
            trailerActionButton()
        }
    }

    /// Request-only titles keep their primary request action out of overflow.
    @ViewBuilder
    private var heroRequestButton: some View {
        if let heroRequest {
            PlozziOSHeroRequestButton(item: item, request: heroRequest)
        }
    }

    @ViewBuilder
    private func trailerActionButton() -> some View {
        if let trailerItem, let onPlayTrailer {
            Button {
                onPlayTrailer(trailerItem)
            } label: {
                TrailerActionButtonLabel(trailer: trailerItem)
            }
            .buttonStyle(
                PlozziOSHeroActionButtonStyle(
                    kind: .secondary,
                    circular: true
                )
            )
            .accessibilityLabel(Text(trailerItem.trailerActionTitle))
        } else if onPlayTrailer != nil {
            // The trailer resolves after the page opens. Reserve its circular slot
            // from the first frame so Play and the other actions do not shift when
            // it arrives.
            Color.clear
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
        }
    }


    @ViewBuilder
    private func playActionButton(
        resume: PlayResumeButtonLabel.ResumeTrailingStyle = .full,
        wrapsText: Bool = false
    ) -> some View {
        if let onRetryPlaybackInventory {
            Button(action: onRetryPlaybackInventory) {
                NoStreamsButtonLabel(
                    isLoading: isRetryingPlaybackInventory,
                    onLight: colorScheme == .dark,
                    fitsAvailableWidth: wrapsText
                )
            }
            .buttonStyle(PlozziOSHeroActionButtonStyle(
                kind: .primary,
                minimumWidth: style == .compactPortrait && !wrapsText ? 180 : nil
            ))
            .disabled(isRetryingPlaybackInventory)
        } else if playableItem != nil || showsPlayPlaceholder {
            let opensMenu = playableItem?.effectiveDiscPlayback(default: discPlaybackDefault) == .openMenu
            Button {
                if let playableItem { onPlay(playableItem, false) }
            } label: {
                PlayResumeButtonLabel(
                    title: opensMenu ? "Open disc menu" : playableItem?.playActionTitle ?? "Play",
                    progress: opensMenu ? nil : playableItem?.resumeProgressFraction,
                    remainingText: opensMenu ? nil : playableItem?.resumeRemainingText,
                    seasonEpisodeText: opensMenu ? nil : playableItem.flatMap { $0.opensExternalSource ? nil : seasonEpisodeText(for: $0) },
                    onLight: colorScheme == .dark,
                    spacing: 10,
                    capsuleWidth: 60,
                    resumeTrailingStyle: resume,
                    isPlaceholder: playableItem == nil,
                    crossfadesPlaceholder: true,
                    separatesEpisodeText: playableItem?.startsWatching ?? false,
                    wrapsText: wrapsText,
                    systemImage: opensMenu ? "opticaldisc" : playableItem?.opensExternalSource == true ? "arrow.up.forward.app" : "play.fill"
                )
            }
            .accessibilityIdentifier("detail-hero-play")
            .contextMenu {
                if let playableItem {
                    DiscPlaybackAlternativeAction(item: playableItem) { onPlay($0, false) }
                    ExternalPlaybackActions(item: playableItem) { onPlay(playableItem.requestingExternalPlayer($0), false) }
                }
                detailContextMenu
            }
            .buttonStyle(PlozziOSHeroActionButtonStyle(kind: .primary))
            .disabled(playableItem == nil)
            .resumePromptAnchor()
        }
    }

    @ViewBuilder
    private func primaryActionButton(_ entry: ActionEntry) -> some View {
        Button {
            actionHandler.perform(
                entry.action,
                on: entry.target,
                context: .none
            )
        } label: {
            Image(systemName: primaryActionSymbol(for: entry))
                .font(.headline)
        }
        .buttonStyle(
            PlozziOSHeroActionButtonStyle(
                kind: .secondary,
                circular: true
            )
        )
        .accessibilityLabel(entry.action.title)
    }

    private func dropEntry(in actions: [ActionEntry]) -> ActionEntry? {
        actions.first { $0.action == .dropShow || $0.action == .undropShow }
    }

    private func sourceVersionMenuButton(
        actions: [PlaybackSourceMenuAction],
        fileBrowserAction: ActionEntry?,
        dropAction: ActionEntry? = nil
    ) -> some View {
        PlaybackSourceMenuTrigger(
            state: sourceMenu,
            actions: actions + [fileBrowserAction, dropAction].compactMap { $0 }.map { entry in
                PlaybackSourceMenuAction(
                    id: "media.\(entry.action.rawValue)",
                    title: entry.action.title,
                    systemImage: entry.action.systemImage
                )
            }
        ) {
            Image(systemName: "ellipsis")
                .font(.headline.weight(.bold))
        }
        .buttonStyle(
            PlozziOSHeroActionButtonStyle(
                kind: .secondary,
                circular: true
            )
        )
        .accessibilityLabel("More actions")
    }

    private func compactPanelActions(from actions: [ActionEntry]) -> [PlaybackSourceMenuAction] {
        var result = inlineActionEntries(from: actions).map { entry in
            PlaybackSourceMenuAction(
                id: "media.\(entry.action.rawValue)",
                title: entry.action.title,
                systemImage: primaryActionSymbol(for: entry)
            )
        }
        // So a collapsed Trailer is still reachable rather than simply gone.
        if let trailerItem, onPlayTrailer != nil {
            result.append(PlaybackSourceMenuAction(
                id: "trailer",
                title: "Trailer",
                systemImage: trailerItem.isYouTubeTrailer ? "arrow.up.right" : "film.fill"
            ))
        }
        return result
    }

    private func performCompactPanelAction(_ id: String) {
        let entries = actions
        if id == "media.browseFiles", let fileBrowserAction = entries.first(where: { $0.action == .browseFiles }) {
            perform(fileBrowserAction)
            return
        }
        if let dropAction = dropEntry(in: entries), id == "media.\(dropAction.action.rawValue)" {
            perform(dropAction)
            return
        }
        if id == "trailer" {
            if let trailerItem, let onPlayTrailer { onPlayTrailer(trailerItem) }
            return
        }
        guard id.hasPrefix("media."),
              let entry = inlineActionEntries(from: entries).first(where: {
                  "media.\($0.action.rawValue)" == id
              }) else {
            return
        }
        perform(entry)
    }

    /// Every entry that can appear inline, in the same order — so a collapsed
    /// one keeps its title/symbol and stays actionable from the "…" menu.
    private func inlineActionEntries(from actions: [ActionEntry]) -> [ActionEntry] {
        actions.filter(\.action.isPrimaryDetailAction)
            + (actions.first { $0.action == .goToSeason }.map { [$0] } ?? [])
    }

    private func primaryActionSymbol(for entry: ActionEntry) -> String {
        switch entry.action {
        case .markWatched:
            return "eye"
        case .markUnwatched:
            return "checkmark.circle.fill"
        case .addToWatchlist:
            return "bookmark"
        case .removeFromWatchlist:
            return "bookmark.fill"
        default:
            return entry.action.systemImage
        }
    }

    @ViewBuilder
    private var detailContextMenu: some View {
        ForEach(contextActions) { entry in
            Button(
                entry.action.title,
                systemImage: entry.action.systemImage
            ) {
                perform(entry)
            }
            .accessibilityLabel(entry.action.title)
            .accessibilityValue(
                // Verbatim: "no accessibility value" is the absence of copy, not
                // a string to translate. `Text("")` made the empty string a
                // catalog key that every language then had to "translate".
                entry.action.accessibilityState.map(Text.init) ?? Text(verbatim: "")
            )
        }
        sourceVersionMenuActions
    }

    @ViewBuilder
    private var sourceVersionMenuActions: some View {
        if sources.count > 1, let selectedSource {
            Picker(
                selection: Binding(
                    get: { selectedSource.accountID },
                    set: onSelectSource
                )
            ) {
                ForEach(sources) { source in
                    Text(source.displayName)
                        .tag(source.accountID)
                }
            } label: {
                Label(selectedSource.displayName, systemImage: "server.rack")
            }
            .pickerStyle(.menu)
        }
        if versions.count > 1 {
            Button("Version", systemImage: "film.stack") {
                isVersionPickerPresented = true
            }
        }
    }

    private var selectedSource: MediaSourceRef? {
        sources.first { $0.accountID == selectedSourceAccountID }
            ?? sources.first
    }

    private var selectedVersion: MediaVersion? {
        versions.first { $0.id == selectedVersionID } ?? versions.first
    }

    private func seasonEpisodeText(for item: MediaItem) -> String? {
        guard item.kind == .episode,
              let season = item.seasonNumber,
              let episode = item.episodeNumber else {
            return nil
        }
        return "S\(season) E\(episode)"
    }

}

struct PlozziOSHeroActionButtonStyle: PrimitiveButtonStyle {
    let kind: TouchHeroActionButtonStyle.Kind
    var circular = false
    var minimumWidth: CGFloat?
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        if #available(iOS 26.0, *), !reducePanelGlass, !reduceTransparency {
            if circular {
                nativeButton(configuration)
                    .buttonBorderShape(.circle)
                    .buttonSizing(.flexible)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(width: 48, height: 48)
            } else {
                nativeButton(configuration)
                    .buttonBorderShape(.roundedRectangle(radius: 24))
                    .buttonSizing(minimumWidth == nil ? .fitted : .flexible)
                    .frame(minWidth: minimumWidth, minHeight: 48)
                    .fixedSize(horizontal: minimumWidth != nil, vertical: true)
            }
        } else {
            Button(role: configuration.role, action: configuration.trigger) {
                configuration.label
                    .tint(kind == .primary ? palette.backgroundBase : palette.primaryText)
            }
            .buttonStyle(TouchHeroActionButtonStyle(
                kind: kind, circular: circular, minimumWidth: minimumWidth
            ))
        }
    }

    @available(iOS 26.0, *)
    @ViewBuilder
    private func nativeButton(_ configuration: Configuration) -> some View {
        let ink = kind == .primary && isEnabled ? palette.backgroundBase : palette.primaryText
        let button = Button(role: configuration.role, action: configuration.trigger) {
            configuration.label
                .font(.headline.weight(.semibold))
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(ink)
                .tint(ink)
                // Keep the native icon slot stable even for short glyphs such as ellipsis.
                .frame(width: circular ? 18 : nil, height: circular ? 18 : nil)
        }
        .controlSize(.large)

        if kind == .primary {
            button
                .buttonStyle(.glassProminent)
                .tint(palette.primaryText)
        } else {
            button.buttonStyle(.glass)
        }
    }
}

struct PlozziOSHeroMetadata: View {
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    enum Mode {
        case home
        case detail
    }
    enum Content {
        case all
        case identity
        case information
    }

    @Environment(\.themePalette) private var palette
    @Environment(\.plozziOSHeroLogoSize) private var logoSize
    @Environment(\.metadataTextScale) private var textScale
    @ScaledMetric(relativeTo: .largeTitle) private var titleFontSize: CGFloat = 34
    @ScaledMetric(relativeTo: .subheadline) private var metadataFontSize: CGFloat = 15
    @ScaledMetric(relativeTo: .body) private var overviewFontSize: CGFloat = 17
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    @State private var availableWidth: CGFloat = 0
    @State private var settledTitleID: String?
    let presentation: HeroPresentation
    let style: HeroArtworkStyle
    let mode: Mode
    var displayedArtworkID: String? = nil
    var fallbackPresentation: HeroPresentation? = nil
    var technicalBadgesOverride: [MediaBadge]? = nil
    var hidesRatings = false
    /// The owning show's name, shown as a breadcrumb link above an episode's own
    /// title in place of the show wordmark. `nil` on every other hero.
    var seriesBreadcrumb: String? = nil
    var onTapBreadcrumb: (() -> Void)? = nil
    /// The subject's own title, when it differs from `presentation.title`.
    var subjectTitle: String? = nil
    var maskedSubjectTitle: LocalizedStringResource? = nil
    var hiddenOverviewMode: SpoilerSettings.Mode? = nil
    /// The air-schedule badge above the title ("New episode every Wednesday"), or
    /// `nil` when there is nothing truthful to say. Matches tvOS.
    var scheduleLine: LocalizedStringResource? = nil
    /// Looks the title up for a logo when the provider has none of its own.
    ///
    /// tvOS has always had this on both its heroes; iOS never did, so a title
    /// whose server carries no logo fell straight to the styled text — most
    /// visibly on a discovery item, which comes from Seerr/TMDb and so has no
    /// provider logo at all, while TMDb itself usually has one.
    var logoFallback: HeroLogoFallback? = nil
    /// A selected Home slide freezes the logo choice it revealed with. Later
    /// enrichment can add a clearer wordmark, but swapping the visible title for
    /// it after the reveal is the clear-text flicker; the frozen choice wins.
    var logoReferencesOverride: [ArtworkReference]? = nil
    /// A selected Home slide freezes its first fully prepared description. Later
    /// payload refreshes may update other chrome, but must not replace a visible
    /// overview with a newly arrived tagline.
    var descriptionOverride: DescriptionOverride? = nil
    /// Compact detail uses a two-line expandable synopsis and a two-genre preview.
    var usesCompactDetailLayout = false
    var content: Content = .all
    var detailPageSettings: DetailPageSettings = .default
    var textSize: HeroTextSize = .default

    struct DescriptionOverride {
        let text: String?
    }

    /// The same lookup tvOS's heroes use. Kinds that have no title art of their
    /// own are excluded rather than searched for one that cannot exist.
    static func tmdbLogoFallback(for item: MediaItem) -> HeroLogoFallback? {
        switch item.kind {
        case .mixedLibrary, .folder, .collection, .playlist, .unknown:
            return nil
        default:
            return HeroLogoFallback(for: item, localizedResolve: { language in
                await ArtworkRouter.shared.artworkURL(.logo, for: item, language: language)
            })
        }
    }

    var body: some View {
        let contextParts =
            usesCompactDetailLayout
            ? factComponents
                + HeroContentPolicy.compactDetailGenres(
                    focused: presentation, root: rootPresentation
                )
            : effectiveGenres
        VStack(
            alignment: style == .compactPortrait ? .center : .leading,
            spacing: 9 * textScale
        ) {
            if content != .information {
                if let scheduleLine {
                    let visible = mode != .detail || seriesBreadcrumb != nil
                        || settledTitleID == (displayedArtworkID ?? presentation.itemID)
                    scheduleBadge(scheduleLine)
                        .opacity(visible ? 1 : 0)
                        .accessibilityHidden(!visible)
                        .transition(.opacity)
                }
                if let seriesBreadcrumb {
                    // The episode is this page's subject, so the show is context
                    // rather than identity — and naming it says both where you are
                    // and that you can leave. See `DetailHeroView` on tvOS.
                    Button {
                        onTapBreadcrumb?()
                    } label: {
                        HStack(spacing: 4) {
                            Text(seriesBreadcrumb)
                                .lineLimit(1)
                            Image(systemName: "chevron.forward")
                                .font(.subheadline.weight(.semibold))
                        }
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .disabled(onTapBreadcrumb == nil)
                    .accessibilityLabel(Text("Go to \(seriesBreadcrumb)"))

                }
                if let title = maskedSubjectTitle.map({ Text($0) }) ?? subjectTitle.map({ Text(verbatim: $0) }) {
                    // `presentation.title` resolves an episode to its *show's* name,
                    // which is right when a series hero fronts an episode but wrong
                    // here: the breadcrumb above already names the show.
                    title
                        .font(textScale == 1 ? .largeTitle : .system(size: titleFontSize * textScale))
                        .fontWeight(.bold)
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    let logoBox = PlozziOSPageLayout.heroLogoBox(
                        for: style, size: logoSize,
                        availableWidth: availableWidth > 0
                            ? availableWidth : PlozziOSPageLayout.heroLogoMaxWidth(for: style),
                        isRunningOnMac: isRunningOnMac && mode == .home
                    )
                    HeroLogoArtwork(
                        references: logoReferencesOverride ?? titlePresentation.logoReferences,
                        asyncFallbackURL: logoFallback,
                        displayedArtworkID: displayedArtworkID ?? presentation.itemID,
                        maxWidth: logoBox.width,
                        maxHeight: logoBox.height,
                        // Never replace a provisional text title with a late logo.
                        // Logo resolution does not gate the page's actions.
                        presentationPolicy: mode == .detail ? .detailEntrance : .whenResolved,
                        alignment: style == .compactPortrait ? .center : .leading
                    ) {
                        Text(titlePresentation.title)
                            .font(isRunningOnMac && mode == .home
                                ? .system(size: titleFontSize * textScale * 28 / 34)
                                : (textScale == 1 ? .largeTitle : .system(size: titleFontSize * textScale)))
                            .fontWeight(.bold)
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(2)
                    }
                    .accessibilityLabel(Text(titlePresentation.title))
                    .modifier(HomeHeroMatch(part: .title, destination: content != .identity))
                    .accessibilityAddTraits(.isHeader)
                    .onPreferenceChange(SettledDetailTitleID.self) { settledTitleID = $0 }
                }
            }

            if content != .identity {
                if effectiveRatingBadge != nil || !contextParts.isEmpty || reservesSeriesMetadata {
                    HStack(spacing: effectiveRatingBadge == nil ? 0 : 10 * textScale) {
                        if let badge = effectiveRatingBadge {
                            MediaBadgeChip(badge: badge)
                        } else if reservesSeriesMetadata {
                            // Runtime often arrives before the taller certificate.
                            MediaBadgeChip(badge: MediaBadge("", style: .rating))
                                .hidden()
                                .frame(width: 0)
                        }
                        if !contextParts.isEmpty {
                            Text(contextParts.joined(separator: "  ·  "))
                                .font(metadataFont.weight(.medium))
                                .lineLimit(usesCompactDetailLayout ? 2 : 1)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if reservesSeriesMetadata {
                            Text(verbatim: " ").font(metadataFont).hidden()
                        }
                    }
                    .foregroundStyle(palette.primaryText.opacity(0.92))
                }

                if let descriptionText {
                    if let hiddenOverviewMode {
                        SpoilerSafeOverviewText(
                            overview: descriptionText, hidesSpoilers: true, mode: hiddenOverviewMode,
                            lineCount: textSize.descriptionLineLimit(base: usesCompactDetailLayout ? 2 : 3),
                            fontSize: overviewFontSize * textScale, reservesSpace: false
                        )
                    } else if usesCompactDetailLayout {
                        ExpandableOverviewText(
                            text: descriptionText,
                            title: subjectTitle ?? presentation.title,
                            lineLimit: textSize.descriptionLineLimit(base: 2),
                            font: textScale == 1 ? .body : .system(size: overviewFontSize * textScale),
                            alignment: .center,
                            style: .inline
                        )
                        .frame(maxWidth: PlozziOSPageLayout.heroTextMaxWidth(for: style))
                    } else {
                        Text(
                            descriptionText.overviewMarkdownWithLegibleLinks(
                                textColor: palette.primaryText,
                                accent: palette.accent
                            )
                        )
                        .font(metadataFont)
                        .plozzForeground(.secondary)
                        .lineLimit(textSize.descriptionLineLimit(base: mode == .home ? 2 : 3))
                        .frame(
                            maxWidth: mode == .home
                                ? PlozziOSPageLayout.homeTextMaxWidth(
                                    for: style, logoSize: logoSize, isRunningOnMac: isRunningOnMac
                                )
                                : PlozziOSPageLayout.heroTextMaxWidth(for: style),
                            alignment: style == .compactPortrait
                                ? .center
                                : .leading
                        )
                        .multilineTextAlignment(
                            style == .compactPortrait ? .center : .leading
                        )
                    }
                } else if reservesSeriesMetadata {
                    Text(verbatim: " ")
                        .font(textScale == 1 ? .body : .system(size: overviewFontSize * textScale))
                        .lineLimit(textSize.descriptionLineLimit(base: 2), reservesSpace: true)
                        .hidden()
                }

                if mode == .home, !effectiveRatings.isEmpty || effectiveFamilyGuidanceAge != nil {
                    RatingsBadgeRow(
                        ratings: effectiveRatings,
                        familyGuidanceAge: effectiveFamilyGuidanceAge
                    )
                    .frame(
                        maxWidth: .infinity,
                        alignment: style == .compactPortrait
                            ? .center
                            : .leading
                    )
                } else if mode == .detail, usesCompactDetailLayout {
                    if !effectiveRatings.isEmpty || !effectiveTechnicalBadges.isEmpty || effectiveFamilyGuidanceAge != nil {
                        DetailHeaderMetadataRow(
                            ratings: effectiveRatings,
                            badges: effectiveTechnicalBadges,
                            familyGuidanceAge: effectiveFamilyGuidanceAge
                        )
                        .padding(.vertical, 8)
                    } else if reservesSeriesMetadata {
                        MetadataMediaBadgeChip(badge: MediaBadge("", style: .prominent))
                            .padding(.vertical, 8)
                            .hidden()
                    }
                } else if mode == .detail,
                    !factComponents.isEmpty
                        || !effectiveRatings.isEmpty
                        || effectiveFamilyGuidanceAge != nil
                        || !effectiveTechnicalBadges.isEmpty
                {
                    AdaptiveMediaMetadataRow(
                        facts: factComponents,
                        ratings: effectiveRatings,
                        badges: effectiveTechnicalBadges,
                        familyGuidanceAge: effectiveFamilyGuidanceAge,
                        centered: style == .compactPortrait
                    )
                }
            }
        }
        .contentTransition(.identity)
        .frame(maxWidth: .infinity, alignment: style == .compactPortrait ? .center : .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 { availableWidth = width }
        }
    }

    // Episode cards initially carry only the parent series identity and artwork.
    private var reservesSeriesMetadata: Bool {
        content == .information && rootPresentation.kind == .series
    }

    private var rootPresentation: HeroPresentation {
        fallbackPresentation ?? presentation
    }

    // The Play episode supplies episode facts, not a new identity for the show.
    private var titlePresentation: HeroPresentation {
        mode == .detail ? rootPresentation : presentation
    }

    private var metadataFont: Font {
        textScale == 1 ? .subheadline : .system(size: metadataFontSize * textScale)
    }

    private var descriptionText: String? {
        if let descriptionOverride {
            return descriptionOverride.text
        }
        return switch mode {
        case .home:
            HeroContentPolicy.homeDescription(for: rootPresentation)
        case .detail:
            HeroContentPolicy.detailDescription(
                focused: presentation,
                root: rootPresentation
            )
        }
    }

    /// The air-schedule badge. Same shape and copy as the tvOS hero so a series
    /// reads identically on both platforms, sized down for a phone.
    @ViewBuilder
    private func scheduleBadge(_ text: LocalizedStringResource) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10 * textScale, style: .continuous)
        Text(text)
            .font(metadataFont.weight(.semibold))
            .foregroundStyle(palette.primaryText)
            .padding(.horizontal, 12 * textScale)
            .padding(.vertical, 6 * textScale)
            .background { shape.fill(.regularMaterial) }
            .overlay { shape.stroke(palette.primaryText.opacity(0.16), lineWidth: textScale) }
            .accessibilityLabel(text)
    }

    private var effectiveRatingBadge: MediaBadge? {
        guard showsContentRatings else { return nil }
        return switch mode {
        case .home:
            rootPresentation.ratingBadge
        case .detail:
            HeroContentPolicy.ratingBadge(
                focused: presentation,
                root: rootPresentation
            )
        }
    }

    private var effectiveGenres: [String] {
        switch mode {
        case .home:
            GenreDisplayFormatter.displayNames(
                for: rootPresentation.genres
            )
        case .detail:
            HeroContentPolicy.genres(
                focused: presentation,
                root: rootPresentation
            )
        }
    }

    @Environment(\.supplementalRatings) private var supplementalRatings

    private var effectiveRatings: [ExternalRating] {
        detailPageSettings.headerRatings(
            from: mode == .home ? rootPresentation.ratings
                : HeroContentPolicy.ratings(focused: presentation, root: rootPresentation,
                                            supplemental: supplementalRatings),
            kind: rootPresentation.kind, isAnime: rootPresentation.isAnime,
            hidesRatings: hidesRatings
        )
    }

    private var effectiveFamilyGuidanceAge: Double? {
        detailPageSettings.headerFamilyGuidanceAge(
            from: mode == .home ? rootPresentation.familyGuidanceAge
                : HeroContentPolicy.familyGuidanceAge(focused: presentation, root: rootPresentation),
            hidesRatings: hidesRatings
        )
    }

    private var effectiveTechnicalBadges: [MediaBadge] {
        HeroContentPolicy.technicalBadges(
            focused: presentation,
            root: rootPresentation,
            override: technicalBadgesOverride
        )
    }

    private var factComponents: [String] {
        HeroContentPolicy.detailFacts(focused: presentation)
    }

}

private struct PlozziOSDetailCredits: View {
    @Environment(\.themePalette) private var palette

    let focused: HeroPresentation
    let root: HeroPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if root.isAnime, !root.studios.isEmpty {
                credit("Studio", values: root.studios)
            } else if [.movie, .series].contains(root.kind),
                      !root.starringNames.isEmpty {
                credit("Starring", values: root.starringNames)
            }

            if !root.isAnime,
               root.kind == .movie,
               !root.directorNames.isEmpty {
                credit("Director", values: root.directorNames)
            }

            if root.isAnime, let sourceMaterial = root.sourceMaterial {
                credit("Based on", values: [sourceMaterial])
            }
        }
        .multilineTextAlignment(.leading)
        #if DEBUG
        .task(id: root.itemID) {
            PlozzLog.app.info(
                "PLZCREDITS title=\(root.title) kind=\(root.kind.rawValue) "
                    + "anime=\(root.isAnime) starring=\(root.starringNames.count) "
                    + "directors=\(root.directorNames.count) studios=\(root.studios.count)"
            )
        }
        #endif
    }

    private func credit(_ label: LocalizedStringResource, values: [String]) -> some View {
        let capped = Array(values.prefix(3))
        return (
            Text(label)
                .foregroundStyle(palette.secondaryText)
            + Text(verbatim: " ")
            + Text(verbatim: capped.formatted())
                .foregroundStyle(palette.primaryText)
        )
        .font(.subheadline.weight(.medium))
        .fixedSize(horizontal: false, vertical: true)
    }

}

struct PlozziOSDetailAudioMuteControl: View {
    let trailer: HeroTrailerController
    let themeMusic: ThemeMusicController?
    let itemID: String?
    let themePlaybackID: String?
    let isActive: Bool

    var body: some View {
        if trailer.isPlaying, trailer.activeSurfaceRole == .detail, let itemID,
           trailer.isShowing(itemID) {
            PlozziOSHeroAudioMuteToolbarButton(isMuted: trailer.isMuted, onToggle: trailer.toggleMuted)
        } else if let themeMusic, let themePlaybackID,
                  themeMusic.isPlaying, !themeMusic.isPreviewing,
                  themeMusic.currentPlaybackID == themePlaybackID, isActive {
            PlozziOSHeroAudioMuteToolbarButton(
                isMuted: themeMusic.isMuted, onToggle: themeMusic.toggleMuted, source: .themeMusic
            )
        }
    }
}

struct PlozziOSHeroAudioMuteToolbarButton: View {
    let isMuted: Bool
    let onToggle: () -> Void
    var source: Source = .trailer

    enum Source {
        case trailer, themeMusic

        func label(isMuted: Bool) -> LocalizedStringResource {
            switch self {
            case .trailer: isMuted ? "Unmute trailer" : "Mute trailer"
            case .themeMusic: isMuted ? "Unmute theme music" : "Mute theme music"
            }
        }
    }

    var body: some View {
        Button(action: onToggle) {
            Label {
                Text(source.label(isMuted: isMuted))
            } icon: {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
        }
        .accessibilityLabel(Text(source.label(isMuted: isMuted)))
        .accessibilityIdentifier(source == .themeMusic ? "theme-music-mute" : "trailer-mute")
    }
}

struct PlozziOSHeroPagingIndicator: View {
    @Environment(\.themePalette) private var palette
    let itemIDs: [String]
    let selectedItemID: String?
    let autoAdvance: Bool
    let autoAdvanceSeconds: Int
    let dwellStart: Date
    /// True while the hero is moving to a slide that isn't the selected one yet.
    /// `dwellStart` still belongs to the outgoing slide until the transition
    /// commits, so without this the incoming bar inherits its progress.
    var isTransitioning: Bool = false
    var pausedGauge: HeroGaugeState?
    let trailerController: HeroTrailerController

    var body: some View {
        let gauge = gauge(at: .now)
        // Drawn in Core Animation. Both the gauge and the page morph are stated
        // once and interpolated by the render server, so they run at the
        // display's full rate without the app doing per-frame work — this row
        // used to redraw itself thirty times a second and cost a steady 7.2% CPU
        // on an iPhone with nothing else happening.
        HeroPagingDotsRepresentable(
            configuration: .init(
                count: itemIDs.count,
                activeIndex: selectedIndex,
                autoAdvance: autoAdvance,
                gaugeFraction: gauge.fraction,
                gaugeRemaining: gauge.remaining,
                rampID: "\(selectedItemID ?? "-")|\(dwellStart.timeIntervalSinceReferenceDate)"
            ),
            tint: UIColor(palette.primaryText)
        )
        .frame(
            width: HeroPagingIndicatorMetrics.rowWidth(count: itemIDs.count),
            height: HeroPagingIndicatorMetrics.dotSize
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hero item")
        .accessibilityValue(accessibilityValue)
    }

    private var selectedIndex: Int {
        guard let selectedItemID,
              let index = itemIDs.firstIndex(of: selectedItemID) else {
            return 0
        }
        return index
    }

    /// Where the gauge stands, decided by the shared rules in `HeroGaugeState`
    /// so this shell cannot drift from tvOS.
    func gauge(at now: Date) -> HeroGaugeState {
        if !isTransitioning, autoAdvance, let pausedGauge { return pausedGauge }
        let trailerIsShowing = selectedItemID.map(trailerController.isShowing) ?? false
        return HeroGaugeState.resolve(
            autoAdvance: autoAdvance,
            dwellStart: dwellStart,
            dwellDuration: Double(autoAdvanceSeconds),
            now: now,
            isTransitioning: isTransitioning,
            trailerElapsed: trailerIsShowing
                ? trailerController.player.currentTime().seconds
                : nil,
            trailerDuration: trailerIsShowing ? trailerController.duration : nil
        )
    }

    private var accessibilityValue: Text {
        guard let selectedItemID,
              let index = itemIDs.firstIndex(of: selectedItemID) else {
            return Text(verbatim: "")
        }
        return Text("\(index + 1) of \(itemIDs.count)")
    }
}

private struct PlozziOSReflectedHeroStage<
    Content: View,
    Reflection: View
>: View {
    @Environment(PlozziOSSidebarGeometryModel.self)
    private var sidebarGeometry
    @State private var windowWidth: CGFloat?

    let height: CGFloat
    var ancestorScale: CGFloat = 1
    /// Detail pages must size the artwork from their own layout, not from the
    /// window position: the interactive push/pop moves that position every frame.
    var ignoresGlobalCover = false
    @ViewBuilder let content: (CGFloat) -> Content
    @ViewBuilder let reflection: (CGFloat, CGFloat) -> Reflection

    var body: some View {
        GeometryReader { proxy in
            let scaledGlobalMinX = proxy.frame(in: .global).minX
            let horizontalScaleGrowth = proxy.size.width
                * (max(ancestorScale, 1) - 1) / 2
            let globalMinX = ignoresGlobalCover
                ? 0
                : scaledGlobalMinX + horizontalScaleGrowth
            let width = ignoresGlobalCover
                ? proxy.size.width
                : (windowWidth ?? proxy.size.width)
            let locallyCoveredWidth = ignoresGlobalCover
                ? 0
                : max(proxy.safeAreaInsets.leading, globalMinX)
            let coveredWidth = ignoresGlobalCover
                ? 0
                : max(
                    locallyCoveredWidth,
                    sidebarGeometry.isVisible
                        ? sidebarGeometry.coveredWidth
                        : 0
                )
            let usableWidth = max(width - coveredWidth, 1)
            let mainOffset = coveredWidth - globalMinX
            ZStack(alignment: .topLeading) {
                if #available(iOS 26.0, *), !sidebarGeometry.isVisible, coveredWidth > 0 {
                    content(usableWidth)
                        .frame(width: usableWidth, height: height)
                        .backgroundExtensionEffect()
                        .offset(x: mainOffset)
                } else {
                    if coveredWidth > 0 {
                        reflection(coveredWidth, usableWidth)
                            .frame(width: coveredWidth, height: height)
                            .offset(x: -globalMinX)
                    }
                    content(usableWidth)
                        .frame(width: usableWidth, height: height)
                        .offset(x: mainOffset)
                }

            }
            .environment(\.plozziOSHeroFitsLandscapeArtwork, sidebarGeometry.isVisible && coveredWidth > 0)
            .onChange(of: locallyCoveredWidth, initial: true) {
                _, locallyCoveredWidth in
                guard !ignoresGlobalCover else { return }
                sidebarGeometry.recordCoveredWidth(locallyCoveredWidth)
            }
            .overlay {
                PlozziOSWindowWidthReader { measuredWidth in
                    guard measuredWidth > 0,
                          windowWidth != measuredWidth else {
                        return
                    }
                    windowWidth = measuredWidth
                }
                .allowsHitTesting(false)
            }
        }
        .frame(height: height)
    }
}

struct PlozziOSFullWidthHeroStage<Content: View>: View {
    @State private var windowWidth: CGFloat?

    let height: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { proxy in
            let globalMinX = proxy.frame(in: .global).minX
            content()
                .frame(
                    width: windowWidth ?? proxy.size.width,
                    height: height
                )
                .offset(x: -globalMinX)
                .overlay {
                    PlozziOSWindowWidthReader { width in
                        guard width > 0, windowWidth != width else { return }
                        windowWidth = width
                    }
                    .allowsHitTesting(false)
                }
        }
        .frame(height: height)
    }
}

private struct PlozziOSWindowWidthReader: UIViewRepresentable {
    let onChange: @MainActor (CGFloat) -> Void

    func makeUIView(context: Context) -> ReportingView {
        let view = ReportingView()
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: ReportingView, context: Context) {
        uiView.onChange = onChange
        uiView.report()
    }

    final class ReportingView: UIView {
        var onChange: (@MainActor (CGFloat) -> Void)?
        private var lastWidth: CGFloat?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        func report() {
            guard let width = window?.bounds.width,
                  width > 0,
                  width != lastWidth,
                  let onChange else {
                return
            }
            lastWidth = width
            Task { @MainActor in
                onChange(width)
            }
        }
    }
}

/// Reports the window's height, so a hero can be sized to the phone it is on
/// rather than to a constant. See ``EnvironmentValues/plozziOSHeroContainerHeight``.
///
/// A `GeometryReader` around the page would report the safe-area content height,
/// which is the wrong measurement (the hero starts under the status bar) and
/// would have to be corrected by adding the insets back — reading the window is
/// the same answer without the correction. Mirrors `PlozziOSWindowWidthReader`.
struct PlozziOSWindowHeightReader: UIViewRepresentable {
    let onChange: @MainActor (CGFloat) -> Void

    func makeUIView(context: Context) -> ReportingView {
        let view = ReportingView()
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: ReportingView, context: Context) {
        uiView.onChange = onChange
        uiView.report()
    }

    final class ReportingView: UIView {
        var onChange: (@MainActor (CGFloat) -> Void)?
        private var lastHeight: CGFloat?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        func report() {
            guard let height = window?.bounds.height,
                  height > 0,
                  height != lastHeight,
                  let onChange else {
                return
            }
            lastHeight = height
            Task { @MainActor in
                onChange(height)
            }
        }
    }
}

struct PlozziOSWindowSafeAreaTopReader: UIViewRepresentable {
    let onChange: @MainActor (CGFloat) -> Void

    func makeUIView(context: Context) -> ReportingView {
        let view = ReportingView()
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: ReportingView, context: Context) {
        uiView.onChange = onChange
        uiView.report()
    }

    final class ReportingView: UIView {
        var onChange: (@MainActor (CGFloat) -> Void)?
        private var lastTop: CGFloat?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        func report() {
            guard let top = window?.safeAreaInsets.top,
                  top != lastTop,
                  let onChange else {
                return
            }
            lastTop = top
            Task { @MainActor in
                onChange(top)
            }
        }
    }
}

struct PlozziOSHomeTabBackground: ViewModifier {
    @Environment(\.tabBarPlacement) private var placement
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    let isActive: Bool
    let sidebar: PlozziOSSidebarGeometryModel

    private var usesClassicBottomBar: Bool {
        guard #unavailable(iOS 26) else { return false }
        return placement == .bottomBar && !isRunningOnMac
    }

    func body(content: Content) -> some View {
        content
            .toolbarBackground(usesClassicBottomBar ? .visible : .hidden, for: .tabBar)
            .background {
                if !usesClassicBottomBar {
                    PlozziOSHomeSidebarOverlapProbe(enabled: isActive, geometryModel: sidebar)
                        .frame(width: 0, height: 0)
                }
            }
    }
}

struct PlozziOSHomeSidebarOverlapProbe: UIViewControllerRepresentable {
    let enabled: Bool
    let geometryModel: PlozziOSSidebarGeometryModel

    func makeUIViewController(context: Context) -> ProbeController {
        ProbeController()
    }

    func updateUIViewController(
        _ controller: ProbeController,
        context: Context
    ) {
        controller.enabled = enabled
        controller.geometryModel = geometryModel
        controller.apply()
    }

    static func dismantleUIViewController(
        _ controller: ProbeController,
        coordinator: ()
    ) {
        controller.restore()
    }

    @MainActor
    final class ProbeController: UIViewController {
        var enabled = false
        weak var geometryModel: PlozziOSSidebarGeometryModel?
        private weak var owner: UITabBarController?
        private var previousLayout: UITabBarController.Sidebar.Layout?
        private var previousStandardAppearance: UITabBarAppearance?
        private var previousScrollEdgeAppearance: UITabBarAppearance?
        private var didApplyTransparency = false
        private var geometryView: GeometryView?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            Task { @MainActor [weak self] in
                self?.apply()
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            if enabled {
                apply()
            }
        }

        override func viewSafeAreaInsetsDidChange() {
            super.viewSafeAreaInsetsDidChange()
            if enabled { apply() }
        }

        func apply() {
            guard enabled, let tabs = tabBarController else {
                restore()
                return
            }
            if owner !== tabs {
                restore()
                owner = tabs
                previousLayout = tabs.sidebar.preferredLayout
                previousStandardAppearance = tabs.tabBar.standardAppearance
                previousScrollEdgeAppearance =
                    tabs.tabBar.scrollEdgeAppearance
                didApplyTransparency = false
                if #available(iOS 26.0, *) {
                    let geometryView = GeometryView()
                    geometryView.probe = self
                    geometryView.isUserInteractionEnabled = false
                    geometryView.accessibilityElementsHidden = true
                    geometryView.translatesAutoresizingMaskIntoConstraints = false
                    tabs.view.addSubview(geometryView)
                    let guide = tabs.contentLayoutGuide
                    NSLayoutConstraint.activate([
                        geometryView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
                        geometryView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
                        geometryView.topAnchor.constraint(equalTo: guide.topAnchor),
                        geometryView.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
                    ])
                    self.geometryView = geometryView
                }
            }
            if !didApplyTransparency {
                didApplyTransparency = true
                tabs.sidebar.preferredLayout = .overlap
                let transparentAppearance = UITabBarAppearance()
                transparentAppearance.configureWithTransparentBackground()
                transparentAppearance.backgroundEffect = nil
                transparentAppearance.backgroundColor = .clear
                transparentAppearance.shadowColor = .clear
                tabs.tabBar.standardAppearance = transparentAppearance
                tabs.tabBar.scrollEdgeAppearance = transparentAppearance
                tabs.tabBar.isTranslucent = true
            }
            if #available(iOS 26.0, *), let window = tabs.view.window {
                let contentFrame = tabs.view.convert(tabs.contentLayoutGuide.layoutFrame, to: window)
                geometryModel?.recordCoveredWidth(max(0, contentFrame.minX))
            }
            let available: Bool
            if #available(iOS 27.0, *) {
                available = tabs.sidebar.isAvailable
            } else {
                available = true
            }
            geometryModel?.setVisible(available && !tabs.sidebar.isHidden)
        }

        func restore() {
            geometryModel?.setVisible(false)
            didApplyTransparency = false
            geometryView?.removeFromSuperview()
            geometryView = nil
            guard let owner else { return }
            owner.sidebar.preferredLayout = previousLayout ?? .automatic
            if let previousStandardAppearance {
                owner.tabBar.standardAppearance = previousStandardAppearance
            }
            owner.tabBar.scrollEdgeAppearance = previousScrollEdgeAppearance
            self.owner = nil
            previousLayout = nil
            previousStandardAppearance = nil
            previousScrollEdgeAppearance = nil
        }

        /// Observe the public guide without replacing SwiftUI's sidebar delegate.
        final class GeometryView: UIView {
            weak var probe: ProbeController?
            private var reportPending = false

            override var frame: CGRect {
                didSet { if frame != oldValue { report() } }
            }

            override func layoutSubviews() {
                super.layoutSubviews()
                report()
            }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                report()
            }

            private func report() {
                guard window != nil, !reportPending else { return }
                reportPending = true
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    reportPending = false
                    guard window != nil else { return }
                    probe?.apply()
                }
            }
        }
    }
}
#endif

