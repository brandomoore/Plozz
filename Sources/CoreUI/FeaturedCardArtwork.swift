#if canImport(SwiftUI)
import CoreModels
import MetadataKit
import SharedRendering
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public enum FeaturedCardLayout {
    static func scrimOpacity(at position: CGFloat) -> Double {
        let scrimStops = FeaturedArtwork.scrimStops
        for (start, end) in zip(scrimStops, scrimStops.dropFirst()) where position <= end.location {
            let progress = min(1, max(0, (position - start.location) / (end.location - start.location)))
            return start.opacity + Double(progress) * (end.opacity - start.opacity)
        }
        return scrimStops.last!.opacity
    }

    public static func releaseRail(
        viewportWidth: CGFloat, leadingInset: CGFloat, metrics: PlozzMetrics, cardStyle: CardStyle, isPhone: Bool
    ) -> (size: CGSize, spacing: CGFloat) {
        #if os(iOS)
        if !metrics.usesDesktopSizing {
            let rail = PlozziOSMediaRailLayout.continueWatchingRail(
                in: viewportWidth, inset: leadingInset, metrics: metrics, cardStyle: cardStyle, isPhone: isPhone
            )
            return (rail.metrics.artworkSize(for: .landscape, showsSeriesArtwork: true), rail.artworkGap)
        }
        #endif
        #if os(tvOS)
        let television = true
        let peek = metrics.homePosterPeek(in: viewportWidth, leadingInset: leadingInset)
        #else
        let television = false
        let peek = metrics.homeRailPeekWidth
        #endif
        return rail(
            viewportWidth: viewportWidth, television: television,
            textWidthScale: max(metrics.scale, metrics.cardTitleFontSize / (television ? 30 : 15)),
            maximumArtworkWidth: metrics.maximumRailArtworkWidth(aspect: 4 / 3, cardStyle: .borderless, showsCaption: false),
            releaseCards: true, desktop: metrics.usesDesktopSizing, leadingInset: leadingInset, peekWidth: peek
        )
    }

    public static func rail(
        viewportWidth: CGFloat, television: Bool, textWidthScale: CGFloat = 1, maximumArtworkWidth: CGFloat? = nil,
        releaseCards: Bool = false, desktop: Bool = false, leadingInset: CGFloat? = nil, peekWidth: CGFloat? = nil
    ) -> (size: CGSize, spacing: CGFloat) {
        let inset = leadingInset ?? (desktop ? DesktopMediaRailLayout.pageInset : (television ? PlozzTheme.Metrics.screenPadding : 20))
        let available = max(1, viewportWidth - inset)
        let spacing: CGFloat = television ? 32 : (releaseCards ? 12 : 16)
        let target: CGFloat = releaseCards ? (television ? 380 : (desktop ? FeaturedArtwork.releaseDesktopWidth : 160)) : (television ? 540 : 360)
        let preferred = MediaRailLayout.wholeCards(
            available: available, preferredSlot: target * textWidthScale, spacing: spacing
        )
        let fit = MediaRailLayout.fit(
            available: available, preferredCount: preferred, spacing: spacing, maximumArtworkWidth: maximumArtworkWidth,
            peekWidth: peekWidth, featured: !releaseCards
        )
        let width = fit.width
        let heightRatio: CGFloat = releaseCards ? FeaturedArtwork.releaseHeightRatio : (television ? 1.25 : 1.125)
        guard television else { return (CGSize(width: width, height: width * heightRatio), fit.spacing) }
        // Native clips need integral bounds. Absorb their rounding in the
        // gutters instead of rounding away some of the reveal.
        let aligned = max(4, (width / 4).rounded(.down) * 4)
        let peek = peekWidth ?? aligned * MediaRailLayout.peekFraction
        let gap = (available - peek) / CGFloat(fit.count) - aligned
        return (CGSize(width: aligned, height: aligned * heightRatio), max(0, gap))
    }

    public static func size(viewportWidth: CGFloat, television: Bool) -> CGSize {
        rail(viewportWidth: viewportWidth, television: television).size
    }
}

/// The editor and the live rail share the same artwork, title and metadata.
public struct FeaturedCardArtwork<Video: View>: View {
    private let item: MediaItem
    private let size: CGSize
    private let spoilerSettings: SpoilerSettings
    private let usesNativeClipping: Bool
    private let subtitle: LocalizedStringResource?
    private let release: UpcomingRelease?
    private let video: Video
    private var isLayoutSample = false
    private var isPictureOnly = false
    private var showsReleaseDate = true
    @State private var resolvedArtwork: ArtworkReference?
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.plozzNativeFocusSurface) private var nativeFocusSurface
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    @Environment(\.plozzSeerConnected) private var seerConnected
    @Environment(\.plozzMetrics) private var metrics
    #if os(tvOS)
    @Environment(\.locale) private var locale
    private struct NativeControl {
        let focus: PlozzCardFocus.Binding
        let action: () -> Void
    }
    private var nativeControl: NativeControl?

    public func nativeButton(focus: PlozzCardFocus.Binding, action: @escaping () -> Void) -> Self {
        var copy = self
        copy.nativeControl = NativeControl(focus: focus, action: action)
        return copy
    }
    #endif

    public init(
        item: MediaItem, size: CGSize, spoilerSettings: SpoilerSettings = .default,
        usesNativeClipping: Bool = false, subtitle: LocalizedStringResource? = nil, release: UpcomingRelease? = nil,
        @ViewBuilder video: () -> Video
    ) {
        self.item = item
        self.size = size
        self.spoilerSettings = spoilerSettings
        self.usesNativeClipping = usesNativeClipping
        self.subtitle = subtitle
        self.release = release
        self.video = video()
    }

    /// The show's picture alone, without logo or text, filling the caller's tile.
    /// Square art (Plex's) is used as is; other sources fall back to the
    /// text-free backdrop, cropped to fit.
    public func pictureOnly() -> Self {
        var copy = self
        copy.isPictureOnly = true
        return copy
    }

    /// For a page that already names the day: shows the air time, when known, instead of the date.
    public func hidingReleaseDate() -> Self {
        var copy = self
        copy.showsReleaseDate = false
        return copy
    }

    private var title: Text {
        spoilerSettings.shouldHideText(for: item)
            ? Text(spoilerSettings.maskedTitle(for: item)) : Text(verbatim: item.title)
    }

    private var listMark: MediaLibraryMark? {
        guard !isLayoutSample, item.discoverySources.contains(.mdbList) else { return nil }
        return MediaLibraryMark.mark(for: item, seerConnected: seerConnected)
    }

    private var metadata: Text? {
        if let subtitle { return Text(subtitle) }
        let value = metadata(rating: item.ratingBadge.map { ContentRatingPresentation($0.label).text })
        return value.isEmpty ? nil : Text(verbatim: value)
    }

    private func metadata(rating: String?) -> String {
        [item.genres.first, item.productionYear.map(String.init), showsContentRatings ? rating : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    public var body: some View {
        if isPictureOnly {
            Color.clear.overlay { artwork }.clipped()
        } else {
            card
        }
    }

    @ViewBuilder private var card: some View {
        #if os(tvOS)
        if let nativeControl {
            nativeButton(control: nativeControl)
        } else {
            standaloneArtwork
        }
        #else
        standaloneArtwork
        #endif
    }

    private var standaloneArtwork: some View {
        Group {
            if usesNativeClipping || nativeFocusSurface {
                layers { artwork }
            } else {
                layers { artwork }.clipShape(RoundedRectangle(cornerRadius: metrics.borderlessLandscapeCornerRadius, style: .continuous))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(subtitle.map { Text($0) } ?? Text(verbatim: metadata(rating: item.officialRating)))
        .accessibilityHint(listMark.map { Text($0.accessibilityLabel) } ?? Text(verbatim: ""), isEnabled: listMark != nil)
    }

    private var releasePictureHeight: CGFloat? {
        guard release != nil else { return nil }
        return max(1, size.height * ContinueWatchingCardShape.mirrorLine)
    }

    private var artwork: FallbackAsyncImage<FeaturedCardPicture, MediaArtworkPlaceholder> {
        let isRelease = release != nil
        let square = isPictureOnly ? artworkPolicy.references(for: item, placement: .squareHero) : []
        // Posters carry the title, so a picture-only tile never falls back to one.
        let wide = item.artworkReferences(for: .homeHero)
            + ((isRelease || isLayoutSample) && !isPictureOnly ? item.artworkReferences(for: .poster) : [])
        return FallbackAsyncImage(
            references: spoilerSettings.shouldHideThumbnail(for: item)
                ? item.protectedSeriesArtworkReferences() : square + wide,
            variant: isLayoutSample ? .posterPreview : .posterCard,
            previewVariant: isLayoutSample ? nil : .posterPreview,
            artworkPolicy: artworkPolicy.forPlacement(square.isEmpty ? .homeHero : .squareHero),
            asyncFallbackURL: { [item, spoilerSettings, isLayoutSample, language = artworkPolicy.artworkLanguage] in
                guard !isLayoutSample, !spoilerSettings.shouldHideThumbnail(for: item) else { return nil }
                return await ArtworkSession.resolveArtwork(background: false) {
                    if isRelease {
                        guard item.supportsExternalArtworkLookup else { return nil }
                        return await ArtworkRouter.shared.heroArtworkURL(for: item, placement: .homeHero, language: language)
                    }
                    return await ArtworkRouter.shared.portraitHeroArtworkURL(for: item, language: language)
                }
            },
            onResolveReference: { if !isLayoutSample { resolvedArtwork = $0 } },
            pinIdentity: isLayoutSample ? nil
                : "\(item.stablePresentationID)|\(isPictureOnly ? "picture" : isRelease ? "release" : "featured")",
            content: { picture($0) }
        ) {
            placeholder
        }
    }

    private var placeholder: MediaArtworkPlaceholder {
        MediaArtworkPlaceholder(tint: .white, glyphSize: size.width * 0.12)
    }

    #if os(tvOS)
    private func nativeButton(control: NativeControl) -> some View {
        artwork.resolvedBitmap { image, identity in
            NativeTVPoster(
                image: image, artworkIdentity: identity,
                treatment: .original, aspectRatio: size.width / size.height,
                fallbackWidth: size.width,
                title: spoilerSettings.shouldHideText(for: item)
                    ? .localized(spoilerSettings.maskedTitle(for: item)) : .content(item.title),
                subtitle: nativeSubtitle,
                overlay: layers(scrimOutset: 40) {
                    if let image {
                        picture(Image(uiImage: image))
                    } else if identity != nil {
                        placeholder
                    }
                },
                rasterizesOverlay: false,
                clipsOverlayToArtwork: false,
                focus: control.focus, action: control.action
            )
            .focused(control.focus.focusState)
            .frame(width: size.width, height: size.height)
        }
    }

    private var nativeSubtitle: String {
        let value = subtitle.map { NativePosterText.localized($0).resolve(locale: locale) }
            ?? metadata(rating: item.officialRating)
        guard let listMark else { return value }
        let status = NativePosterText.localized(listMark.accessibilityLabel).resolve(locale: locale)
        return [value, status].filter { !$0.isEmpty }.joined(separator: ", ")
    }
    #endif

    private func layers<Artwork: View>(
        scrimOutset: CGFloat = 0, @ViewBuilder artwork: () -> Artwork
    ) -> some View {
        ZStack(alignment: .bottomLeading) {
            artwork()
                .frame(width: size.width, height: size.height)
            video
                .frame(width: size.width, height: size.height)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            scrim(outset: scrimOutset)
                .allowsHitTesting(false)
            if listMark != nil {
                MediaCardPlaybackIndicators(item: item, showsProgressBar: false, badgeInset: metrics.cardInset)
                    .statusOnly
                    .frame(width: size.width, height: size.height)
            }
            Group {
                if let release {
                    ReleaseCardCaption(width: size.width, cue: release.cardCue,
                                       fontSize: metrics.resumeChipFontSize, inset: metrics.releaseCaptionInset) {
                        FeaturedCardLogo(item: item, title: title, size: size, artwork: resolvedArtwork,
                                         releasePictureHeight: releasePictureHeight)
                    } stamp: {
                        if showsReleaseDate {
                            ReleaseDateStamp(date: release.date)
                        } else if release.datePrecision == .dateAndTime {
                            Text(release.date, format: .dateTime.hour().minute())
                                .font(.system(size: metrics.resumeChipFontSize, weight: .medium))
                                .foregroundStyle(.white)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        FeaturedCardLogo(item: item, title: title, size: size, artwork: resolvedArtwork,
                                         isLayoutSample: isLayoutSample)
                        if let metadata {
                            FeaturedCardCaptionText(text: metadata, role: .metadata)
                        }
                    }
                    .padding(size.width * 0.065)
                }
            }
            .allowsHitTesting(false)
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: "featured-card")
        .background(.black)
    }

    private func picture(_ image: Image) -> FeaturedCardPicture {
        FeaturedCardPicture(image: image, releaseAspect: release == nil || isPictureOnly ? nil : FeaturedArtwork.releaseAspect(in: size))
    }

    private struct FeaturedCardPicture: View {
        let image: Image
        let releaseAspect: CGFloat?
        @Environment(\.plozzReduceTransparency) private var reduceTransparency

        var body: some View {
            if let releaseAspect {
                FeaturedArtwork.releasePicture(image, aspect: releaseAspect, reduceTransparency: reduceTransparency)
            } else {
                ArtworkFillImage(image)
            }
        }
    }

    private func scrim(outset: CGFloat) -> some View {
        let height = size.height + 2 * outset
        return FeaturedArtwork.scrim(height: size.height, outset: outset)
            .opacity(release == nil ? 1 : ContinueWatchingCardShape.scrimDepth)
            .frame(width: size.width + 2 * outset, height: height)
            .frame(width: size.width, height: size.height)
    }
}

extension EnvironmentValues {
    @Entry var releaseCardReferenceDate: Date? = nil
}

struct ReleaseDateStamp: View {
    let date: Date
    @Environment(\.releaseCardReferenceDate) private var referenceDate
    @Environment(\.plozzMetrics) private var metrics

    var body: some View {
        ReleaseDayMark(date: date, referenceDate: referenceDate ?? .now, baseSize: metrics.cardTitleFontSize)
            .foregroundStyle(.white)
    }
}

private struct FeaturedCardLogo: View {
    let item: MediaItem
    let title: Text
    let size: CGSize
    let artwork: ArtworkReference?
    var releasePictureHeight: CGFloat?
    var isLayoutSample = false
    private var compact: Bool { releasePictureHeight != nil }
    @Environment(\.plozzMetrics) private var metrics
    @State private var logoTone: ResolvedLogoTone?
    @State private var artworkTone: HeroBackgroundSample?
    @State private var frame = CGRect.zero

    private struct SampleRequest: Equatable {
        let artwork: ArtworkReference?
        let frame: CGRect
        let size: CGSize
        let pictureHeight: CGFloat?
    }

    private var needsHelp: Double? {
        guard let logoTone, let artworkTone else { return nil }
        return 1 - ContinueWatchingCardShape.separation(logo: logoTone, background: artworkTone)
    }

    var body: some View {
        HeroLogoArtwork(
            references: item.artworkReferences(for: .logo),
            asyncFallbackURL: isLayoutSample ? nil : .card(for: item),
            maxWidth: size.width * (compact ? 0.55 : 0.72), maxHeight: size.height * (compact ? 0.26 : 0.19),
            constrainsToBounds: true, presentationPolicy: compact ? .whenResolved : .whenReady,
            haloStyle: .gentle, logoNeedsHelp: needsHelp,
            onResolve: { logoTone = $0 }
        ) {
            if compact {
                title.font(.system(size: metrics.cardTitleFontSize, weight: .bold))
                    .foregroundStyle(.white).lineLimit(2)
            } else {
                FeaturedCardCaptionText(text: title, role: .title)
            }
        }
        .environment(\.colorScheme, .dark)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("featured-card")) } action: { frame = $0 }
        .task(id: SampleRequest(artwork: artwork, frame: frame, size: size, pictureHeight: releasePictureHeight)) {
            artworkTone = nil
            #if canImport(UIKit)
            guard let artwork, !frame.isEmpty, size.width > 0, size.height > 0,
                  let image = await ArtworkImageCache.shared.image(for: artwork, variant: .posterCard),
                  image.size.width > 0, image.size.height > 0 else { return }
            let pictureHeight = releasePictureHeight ?? size.height
            let scale = max(size.width / image.size.width, pictureHeight / image.size.height)
            let width = image.size.width * scale
            let height = image.size.height * scale
            // Map both ends of the logo back to the original, folding at the mirror line.
            let top = pictureHeight - abs(pictureHeight - frame.minY)
            let bottom = pictureHeight - abs(pictureHeight - frame.maxY)
            let upper = min(top, bottom)
            let lower = frame.minY < pictureHeight && frame.maxY > pictureHeight ? pictureHeight : max(top, bottom)
            let region = CGRect(
                x: (frame.minX + (width - size.width) / 2) / width,
                y: (upper + (height - pictureHeight) / 2) / height,
                width: frame.width / width, height: (lower - upper) / height
            )
            let sample = await HeroBackgroundSampler.sample(
                artwork: FirstPaintArtwork(image: image, reference: artwork, variant: .posterCard), region: region
            )
            guard !Task.isCancelled else { return }
            if let sample {
                let remaining = 1 - FeaturedCardLayout.scrimOpacity(at: frame.midY / size.height)
                    * (compact ? ContinueWatchingCardShape.scrimDepth : 1)
                artworkTone = HeroBackgroundSample(
                    red: sample.red * remaining, green: sample.green * remaining,
                    blue: sample.blue * remaining, luminance: sample.luminance * remaining
                )
            }
            #endif
        }
    }
}

struct FeaturedCardCaptionText: View {
    enum Role { case title, metadata }
    let text: Text
    let role: Role
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(text: Text, role: Role) {
        self.text = text
        self.role = role
    }

    private var font: Font {
        #if os(tvOS)
        let traits = UITraitCollection(preferredContentSizeCategory: dynamicTypeSize.plozzContentSizeCategory)
        let pointSize = UIFont.preferredFont(
            forTextStyle: role == .title ? .title2 : .subheadline, compatibleWith: traits
        ).pointSize
        return .system(size: pointSize, weight: role == .title ? .bold : .medium)
        #else
        return role == .title ? .title2.bold() : .subheadline.weight(.medium)
        #endif
    }

    var body: some View {
        text
            .font(font)
            .foregroundStyle(.white.opacity(role == .title ? 1 : 0.9))
            .lineLimit(role == .title ? 3 : 2)
            #if os(tvOS)
            .minimumScaleFactor(1)
            .fixedSize(horizontal: false, vertical: true)
            #endif
    }
}

public extension FeaturedCardArtwork where Video == EmptyView {
    static func layoutSample(item: MediaItem, size: CGSize, spoilers: SpoilerSettings) -> Self {
        var sample = Self(item: item, size: size, spoilerSettings: spoilers, usesNativeClipping: true)
        sample.isLayoutSample = true
        return sample
    }

    init(
        item: MediaItem, size: CGSize, spoilerSettings: SpoilerSettings = .default,
        usesNativeClipping: Bool = false
    ) {
        self.init(
            item: item, size: size, spoilerSettings: spoilerSettings, usesNativeClipping: usesNativeClipping
        ) { EmptyView() }
    }
}
#endif
