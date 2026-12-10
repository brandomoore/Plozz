#if canImport(SwiftUI)
import CoreModels
import CoreText
import MetadataKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public enum UpcomingReflectionPreview: String, Sendable {
    case current = "A", blended = "B"
}

public extension EnvironmentValues {
    @Entry var upcomingReflectionPreview: UpcomingReflectionPreview?
}

private enum FeaturedCardScrim {
    case featured, release, blendedRelease

    typealias Stop = (location: CGFloat, opacity: Double)
    private static let featuredStops: [Stop] = [(0.35, 0), (0.65, 0.42), (1, 0.88)]
    private static let releaseStops: [Stop] = featuredStops.map {
        ($0.location, $0.opacity * ContinueWatchingCardShape.scrimDepth)
    }
    // Redistribute the existing footer shading rather than stacking a second scrim on it.
    private static let blendedStops: [Stop] = (0...8).map { index in
        let y = CGFloat(index) / 8
        let top = 0.16
        return (y, top + (releaseStops.last!.opacity - top) * ArtworkGradientRamp.eased(y, bias: 1))
    }

    var stops: [Stop] {
        switch self {
        case .featured: Self.featuredStops
        case .release: Self.releaseStops
        case .blendedRelease: Self.blendedStops
        }
    }

    func opacity(at position: CGFloat) -> Double {
        for (start, end) in zip(stops, stops.dropFirst()) where position <= end.location {
            let progress = min(1, max(0, (position - start.location) / (end.location - start.location)))
            return start.opacity + Double(progress) * (end.opacity - start.opacity)
        }
        return stops.last!.opacity
    }
}

public enum FeaturedCardLayout {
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
        #else
        let television = false
        #endif
        return rail(
            viewportWidth: viewportWidth, television: television,
            textWidthScale: max(metrics.scale, metrics.cardTitleFontSize / (television ? 30 : 15)),
            maximumArtworkWidth: metrics.maximumRailArtworkWidth(aspect: 4 / 3, cardStyle: .borderless, showsCaption: false),
            releaseCards: true, desktop: metrics.usesDesktopSizing, leadingInset: leadingInset
        )
    }

    public static func rail(
        viewportWidth: CGFloat, television: Bool, textWidthScale: CGFloat = 1, maximumArtworkWidth: CGFloat? = nil,
        releaseCards: Bool = false, desktop: Bool = false, leadingInset: CGFloat? = nil
    ) -> (size: CGSize, spacing: CGFloat) {
        let inset = leadingInset ?? (desktop ? DesktopMediaRailLayout.pageInset : (television ? PlozzTheme.Metrics.screenPadding : 20))
        let available = max(1, viewportWidth - inset)
        let spacing: CGFloat = television ? 32 : (releaseCards ? 12 : 16)
        let target: CGFloat = releaseCards ? (television ? 380 : (desktop ? 250 : 160)) : (television ? 540 : 360)
        let preferred = MediaRailLayout.wholeCards(
            available: available, preferredSlot: target * textWidthScale, spacing: spacing
        )
        let count = MediaRailLayout.fittingCount(
            preferred, available: available, spacing: spacing, maximumArtworkWidth: maximumArtworkWidth
        )
        let width = MediaRailLayout.slotWidth(available: available, count: count, spacing: spacing)
        let heightRatio: CGFloat = releaseCards ? 0.75 : (television ? 1.25 : 1.125)
        guard television else { return (CGSize(width: width, height: width * heightRatio), spacing) }
        // Native clips need integral bounds. Absorb their rounding in the
        // gutters instead of rounding away some of the quarter-card reveal.
        let aligned = max(4, (width / 4).rounded(.down) * 4)
        let gap = (available - aligned * (CGFloat(count) + MediaRailLayout.peekFraction)) / CGFloat(count)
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
    @State private var resolvedArtwork: ArtworkReference?
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.plozzNativeFocusSurface) private var nativeFocusSurface
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.upcomingReflectionPreview) private var reflectionPreview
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

    private var title: Text {
        spoilerSettings.shouldHideText(for: item)
            ? Text(spoilerSettings.maskedTitle(for: item)) : Text(verbatim: item.title)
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
    }

    private var releasePictureHeight: CGFloat? {
        guard release != nil else { return nil }
        return max(1, size.height * ContinueWatchingCardShape.mirrorLine)
    }

    private var scrimStyle: FeaturedCardScrim {
        guard release != nil else { return .featured }
        return reflectionPreview == .blended ? .blendedRelease : .release
    }

    private var artwork: FallbackAsyncImage<FeaturedCardPicture, MediaArtworkPlaceholder> {
        let isRelease = release != nil
        return FallbackAsyncImage(
            references: spoilerSettings.shouldHideThumbnail(for: item)
                ? item.seriesArtworkReferences() : item.artworkReferences(for: .homeHero)
                    + (isRelease ? item.artworkReferences(for: .poster) : []),
            variant: .posterCard,
            previewVariant: .posterPreview,
            artworkPolicy: artworkPolicy.forPlacement(.homeHero),
            asyncFallbackURL: { [item, spoilerSettings, language = artworkPolicy.artworkLanguage] in
                guard !spoilerSettings.shouldHideThumbnail(for: item) else { return nil }
                return await ArtworkSession.resolveArtwork(background: false) {
                    if isRelease {
                        guard item.supportsExternalArtworkLookup else { return nil }
                        return await ArtworkRouter.shared.heroArtworkURL(for: item, placement: .homeHero, language: language)
                    }
                    return await ArtworkRouter.shared.portraitHeroArtworkURL(for: item, language: language)
                }
            },
            onResolveReference: { resolvedArtwork = $0 },
            pinIdentity: "\(item.stablePresentationID)|\(isRelease ? "release" : "featured")",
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
                subtitle: subtitle.map { NativePosterText.localized($0).resolve(locale: locale) }
                    ?? metadata(rating: item.officialRating),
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
            Group {
                if let release {
                    HStack(alignment: .lastTextBaseline, spacing: size.width * 0.04) {
                        VStack(alignment: .leading, spacing: 12) {
                            FeaturedCardLogo(item: item, title: title, size: size, artwork: resolvedArtwork,
                                             releasePictureHeight: releasePictureHeight, scrim: scrimStyle)
                            Text(release.cardCue)
                                .font(.system(size: metrics.resumeChipFontSize, weight: .medium))
                                .foregroundStyle(.white.opacity(0.9))
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .bottomLeading)
                        ReleaseDateStamp(date: release.date)
                    }
                    .padding(.horizontal, metrics.resumeChipInset)
                    // Place the visible baseline, not the date font's empty descender area, at the inset.
                    .alignmentGuide(.bottom) { $0[.lastTextBaseline] + metrics.resumeChipInset }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        FeaturedCardLogo(item: item, title: title, size: size, artwork: resolvedArtwork)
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
        FeaturedCardPicture(image: image, releaseAspect: releasePictureHeight.map { size.width / $0 },
                            softensFoot: reflectionPreview != nil)
    }

    private struct FeaturedCardPicture: View {
        let image: Image
        let releaseAspect: CGFloat?
        let softensFoot: Bool
        @Environment(\.plozzReduceTransparency) private var reduceTransparency

        var body: some View {
            if let releaseAspect {
                // Mirror the visible crop, including when the only source is a tall poster.
                ExtendedArtworkFill(picture: Color.clear.overlay { ArtworkFillImage(image) }.clipped(),
                                    artworkAspectRatio: releaseAspect, sideCrop: 0)
                    .softensReflectionFoot(softensFoot && !reduceTransparency)
            } else {
                ArtworkFillImage(image)
            }
        }
    }

    private func scrim(outset: CGFloat) -> some View {
        let height = size.height + 2 * outset
        // Extend the edge colors without moving the fade inside the artwork.
        return LinearGradient(stops: scrimStyle.stops.map {
            .init(color: .black.opacity($0.opacity), location: ($0.location * size.height + outset) / height)
        }, startPoint: .top, endPoint: .bottom)
            .frame(width: size.width + 2 * outset, height: height)
            .frame(width: size.width, height: size.height)
    }
}

extension EnvironmentValues {
    @Entry var releaseCardReferenceDate: Date? = nil
}

struct ReleaseDateStamp: View {
    #if canImport(UIKit)
    private typealias SystemFont = UIFont
    #else
    private typealias SystemFont = NSFont
    #endif
    let date: Date
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var direction
    @Environment(\.releaseCardReferenceDate) private var referenceDate
    @Environment(\.plozzMetrics) private var metrics

    var body: some View {
        let thisWeek = calendar.isDate(date, equalTo: referenceDate ?? .now, toGranularity: .weekOfYear)
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
        let label = date.formatted(thisWeek ? style.weekday(.abbreviated) : style.month(.abbreviated))
        VStack(alignment: .trailing, spacing: 0) {
            line(label.uppercased(with: locale), font: .systemFont(ofSize: metrics.cardTitleFontSize * 0.74, weight: .bold))
            line(date.formatted(style.day()), font: .systemFont(ofSize: metrics.cardTitleFontSize * 1.85, weight: .semibold))
        }
        .foregroundStyle(.white)
        .fixedSize()
        .accessibilityHidden(true)
    }

    private func line(_ value: String, font: SystemFont) -> some View {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [.font: font]))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        // The layout box includes the final glyph's side bearing, especially noticeable on a large 1.
        let bearing = direction == .rightToLeft ? ink.minX : CTLineGetTypographicBounds(line, nil, nil, nil) - ink.maxX
        return Text(verbatim: value).font(Font(font))
            .padding(.trailing, -bearing)
    }
}

private struct FeaturedCardLogo: View {
    let item: MediaItem
    let title: Text
    let size: CGSize
    let artwork: ArtworkReference?
    var releasePictureHeight: CGFloat?
    var scrim: FeaturedCardScrim = .featured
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
        let scrim: FeaturedCardScrim
    }

    private var needsHelp: Double? {
        guard let logoTone, let artworkTone else { return nil }
        return 1 - ContinueWatchingCardShape.separation(logo: logoTone, background: artworkTone)
    }

    var body: some View {
        HeroLogoArtwork(
            references: item.artworkReferences(for: .logo),
            asyncFallbackURL: HeroLogoFallback(for: item, localizedResolve: { [item] language in
                await ArtworkSession.resolveArtwork(background: false) {
                    await ArtworkRouter.shared.artworkURL(.logo, for: item, language: language)
                }
            }),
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
        .task(id: SampleRequest(artwork: artwork, frame: frame, size: size, pictureHeight: releasePictureHeight, scrim: scrim)) {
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
                let remaining = 1 - scrim.opacity(at: frame.midY / size.height)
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
