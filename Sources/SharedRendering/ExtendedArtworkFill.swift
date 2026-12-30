#if canImport(SwiftUI)
import SwiftUI

public struct PortraitPlaybackHeightKey: PreferenceKey {
    public static let defaultValue: CGFloat = 0

    public static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct PortraitPlaybackReflectionHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

public extension EnvironmentValues {
    var portraitPlaybackReflectionHeight: CGFloat {
        get { self[PortraitPlaybackReflectionHeightKey.self] }
        set { self[PortraitPlaybackReflectionHeightKey.self] = newValue }
    }
}

#if os(iOS) || os(macOS)
private struct PortraitPlaybackReflection: ViewModifier {
    let enabled: Bool
    let scale: CGFloat
    @State private var contentHeight: CGFloat = 0

    func body(content: Content) -> some View {
        if enabled {
            content
                .environment(\.portraitPlaybackReflectionHeight, contentHeight * scale)
                .onPreferenceChange(PortraitPlaybackHeightKey.self) { contentHeight = $0 }
        } else {
            content
        }
    }
}
#endif

public extension View {
    func fittingPortraitPlaybackReflection(_ enabled: Bool, scale: CGFloat = 1) -> some View {
        #if os(iOS) || os(macOS)
        modifier(PortraitPlaybackReflection(enabled: enabled, scale: scale))
        #else
        self
        #endif
    }
}

public struct ArtworkFillImage: View {
    private let image: Image

    public init(_ image: Image) {
        self.image = image
    }

    public var body: some View {
        image
            .resizable()
            .aspectRatio(contentMode: .fill)
    }
}

package struct FolderCoverImage: View {
    let image: Image
    let cornerRadius: CGFloat

    package init(_ image: Image, cornerRadius: CGFloat) {
        self.image = image
        self.cornerRadius = cornerRadius
    }

    package var body: some View {
        image.resizable().scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

public struct ExtendedArtworkGeometry: Equatable, Sendable {
    public let pictureHeight: CGFloat
    public let reflectionHeight: CGFloat
    public let renderedWidth: CGFloat
    public let sideReflectionWidth: CGFloat

    public init(
        slot: CGSize, artworkAspectRatio: CGFloat, sideCrop: CGFloat,
        minimumReflectionShare: CGFloat = 0, minimumReflectionHeight: CGFloat = 0
    ) {
        let width = max(0, slot.width)
        let height = max(0, slot.height)
        let aspect = artworkAspectRatio > 0 ? artworkAspectRatio : 16.0 / 9.0
        let visible = min(1, max(0.5, 1 - 2 * max(0, sideCrop)))
        let pictureBudget = min(
            height / (1 + max(0, minimumReflectionShare)),
            height - min(height, max(0, minimumReflectionHeight))
        )
        renderedWidth = minimumReflectionShare > 0 || minimumReflectionHeight > 0
            ? min(width / visible, pictureBudget * aspect)
            : width / visible
        pictureHeight = min(pictureBudget, renderedWidth / aspect)
        reflectionHeight = max(0, height - pictureHeight)
        sideReflectionWidth = max(0, (width - renderedWidth) / 2)
    }

    public var reflectionStart: CGFloat {
        let total = pictureHeight + reflectionHeight
        guard total > 0 else { return 1 }
        return pictureHeight / total
    }
}

public struct ExtendedArtworkFill<Picture: View>: View {
    private let picture: Picture
    private let artworkAspectRatio: CGFloat
    private let sideCrop: CGFloat
    private let minimumReflectionShare: CGFloat
    private let progressivelyBlursReflection: Bool
    private var softensFoot = false
    private var reflectionPicture: Picture?
    @Environment(\.portraitPlaybackReflectionHeight) private var playbackReflectionHeight

    public init(
        picture: Picture,
        artworkAspectRatio: CGFloat = ContinueWatchingCardShape.artworkAspectRatio,
        sideCrop: CGFloat = ContinueWatchingCardShape.artworkSideCrop,
        minimumReflectionShare: CGFloat = 0,
        progressivelyBlursReflection: Bool = false
    ) {
        self.picture = picture
        self.artworkAspectRatio = artworkAspectRatio
        self.sideCrop = sideCrop
        self.minimumReflectionShare = minimumReflectionShare
        self.progressivelyBlursReflection = progressivelyBlursReflection
    }

    package func reflectionSource(_ picture: Picture) -> Self {
        var copy = self
        copy.reflectionPicture = picture
        return copy
    }

    public func softensReflectionFoot(_ enabled: Bool) -> Self {
        var copy = self
        copy.softensFoot = enabled
        return copy
    }

    public var body: some View {
        GeometryReader { geo in
            let geometry = ExtendedArtworkGeometry(
                slot: geo.size,
                artworkAspectRatio: artworkAspectRatio,
                sideCrop: sideCrop,
                minimumReflectionShare: minimumReflectionShare,
                minimumReflectionHeight: minimumReflectionShare > 0
                    ? min(geo.size.height * 0.30, playbackReflectionHeight) : 0
            )
            ZStack(alignment: .top) {
                sizedPicture(geometry)
                if progressivelyBlursReflection, geometry.sideReflectionWidth > 0 {
                    HStack(spacing: 0) {
                        sideReflectionBlur(geometry, leading: true)
                        Spacer(minLength: 0)
                        sideReflectionBlur(geometry, leading: false)
                    }
                    .frame(width: geo.size.width, height: geometry.pictureHeight)
                }
                if geometry.reflectionHeight > 0 {
                    reflection(geometry, width: geo.size.width)
                        .offset(y: geometry.pictureHeight - ExtendedArtworkWash.seamOverlap)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .clipped()
        }
    }

    private func sideReflectionBlur(_ geometry: ExtendedArtworkGeometry, leading: Bool) -> some View {
        let radius = geometry.sideReflectionWidth * 0.35
        let halo = ceil(radius * 3)
        return Color.clear
            .frame(width: geometry.sideReflectionWidth, height: geometry.pictureHeight)
            .overlay(alignment: leading ? .trailing : .leading) {
                (reflectionPicture ?? picture)
                    .frame(width: geometry.renderedWidth, height: geometry.pictureHeight)
                    .scaleEffect(x: -1, y: 1)
                    .offset(x: leading ? ExtendedArtworkWash.sideSeamOverlap : -ExtendedArtworkWash.sideSeamOverlap)
            }
            .padding(halo)
            .clipped()
            .blur(radius: radius)
            .padding(-halo)
            .mask {
                LinearGradient(
                    stops: ArtworkGradientRamp.stops(peak: 1, from: 0, to: 1),
                    startPoint: leading ? .trailing : .leading,
                    endPoint: leading ? .leading : .trailing
                )
            }
    }

    private func sizedPicture(_ geometry: ExtendedArtworkGeometry, reflected: Bool = false) -> some View {
        let sized = (reflected ? reflectionPicture ?? picture : picture)
            .frame(width: geometry.renderedWidth, height: geometry.pictureHeight)
        let mirror = (reflectionPicture ?? picture)
            .frame(width: geometry.renderedWidth, height: geometry.pictureHeight)
        return ZStack {
            if geometry.sideReflectionWidth > 0 {
                let offset = max(0, geometry.renderedWidth - ExtendedArtworkWash.sideSeamOverlap)
                mirror.scaleEffect(x: -1, y: 1).offset(x: -offset)
                mirror.scaleEffect(x: -1, y: 1).offset(x: offset)
                sized.clipped()
            } else {
                sized
            }
        }
    }

    private func reflection(_ geometry: ExtendedArtworkGeometry, width: CGFloat) -> some View {
        Color.clear
            .frame(width: width, height: geometry.reflectionHeight + ExtendedArtworkWash.seamOverlap)
            .overlay(alignment: .top) {
                sizedPicture(geometry, reflected: true)
                    .scaleEffect(x: 1, y: -1)
            }
            .overlay {
                if progressivelyBlursReflection {
                    reflectionBlur(geometry, radius: geometry.reflectionHeight * 0.12, from: 0, to: 0.55)
                    reflectionBlur(geometry, radius: geometry.reflectionHeight * 0.32, from: 0.2, to: 1)
                } else if softensFoot {
                    reflectionBlur(geometry, radius: 3, from: 0, to: 1, peak: 0.75, bias: 8)
                }
            }
            .overlay {
                LinearGradient(
                    gradient: ExtendedArtworkWash.gradient,
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
    }

    private func reflectionBlur(
        _ geometry: ExtendedArtworkGeometry, radius: CGFloat, from start: CGFloat, to end: CGFloat,
        peak: CGFloat = 1, bias: CGFloat = 1
    ) -> some View {
        let halo = ceil(radius * 3)
        return Color.clear
            .overlay(alignment: .top) {
                sizedPicture(geometry, reflected: true).scaleEffect(x: 1, y: -1)
            }
            .padding(halo)
            .clipped()
            .blur(radius: radius)
            .padding(-halo)
            .mask {
                LinearGradient(
                    stops: ArtworkGradientRamp.stops(peak: peak, from: start, to: end, bias: bias),
                    startPoint: .top, endPoint: .bottom
                )
            }
    }
}

extension ExtendedArtworkFill where Picture == ArtworkFillImage {
    public init(
        image: Image,
        artworkAspectRatio: CGFloat = ContinueWatchingCardShape.artworkAspectRatio,
        sideCrop: CGFloat = ContinueWatchingCardShape.artworkSideCrop,
        minimumReflectionShare: CGFloat = 0,
        progressivelyBlursReflection: Bool = false
    ) {
        self.init(
            picture: ArtworkFillImage(image),
            artworkAspectRatio: artworkAspectRatio,
            sideCrop: sideCrop,
            minimumReflectionShare: minimumReflectionShare,
            progressivelyBlursReflection: progressivelyBlursReflection
        )
    }
}

public enum ContinueWatchingCardShape {
    public static let artworkAspectRatio: CGFloat = 16.0 / 9.0
    public static let artworkSideCrop: CGFloat = 0.03
    public static let reflectionShare: CGFloat = 0.135
    public static let portraitReflectionShare: CGFloat = 0.10

    public static let portraitAspectRatio: CGFloat = 2.0 / 3.0

    public static let portraitGeometry = ExtendedArtworkGeometry(
        slot: CGSize(width: portraitAspectRatio, height: 1),
        artworkAspectRatio: portraitAspectRatio, sideCrop: 0,
        minimumReflectionShare: portraitReflectionShare
    )

    public static let aspectRatio: CGFloat = {
        let usableWidth = 1 - 2 * artworkSideCrop
        let pictureHeight = usableWidth <= 0 ? 1 : (1 / usableWidth) * 9 / 16
        return 1 / (pictureHeight * (1 + reflectionShare))
    }()

    public static let widthScale: CGFloat = 0.80

    public static let geometry = ExtendedArtworkGeometry(
        slot: CGSize(width: aspectRatio, height: 1),
        artworkAspectRatio: artworkAspectRatio,
        sideCrop: artworkSideCrop
    )

    public static let mirrorLine: CGFloat = geometry.reflectionStart

    public static let scrimStart: CGFloat = 0.66

    public static let scrimDepth: CGFloat = 0.68

    public static let logoWidthFraction: CGFloat = 0.78

    public static let logoHeightFraction: CGFloat = 0.48

    public static let logoEdgeInsetFraction: CGFloat = 0.10

    public static let logoMaxHeightFraction: CGFloat = 0.58

    public static func logoBox(cardWidth: CGFloat, stage: CGFloat, edgeInset: CGFloat) -> CGSize {
        let margin = max(cardWidth * logoEdgeInsetFraction, edgeInset)
        return HeroLogoFit.pinnedBox(
            budget: CGSize(width: cardWidth * logoWidthFraction, height: stage * logoHeightFraction),
            drawnWidth: max(1, cardWidth - 2 * margin),
            maxHeight: stage * logoMaxHeightFraction
        )
    }

    public static let logoCenter: CGFloat = 0.455

    public static let artworkDim: CGFloat = 0.40

    package static let darkArtworkDimScale: CGFloat = 0.38

    package static let fullDimLuminance: Double = 0.45

    public static let artworkDimBoost: CGFloat = 0.25

    package static let dimLuminanceThreshold: Double = 0.35

    package static let dimColorThreshold: Double = 1.0

    package static let brightInkForSelfContrast: Double = 0.45

    public static let logoSampleRegion = CGRect(x: 0.12, y: 0.29, width: 0.76, height: 0.45)

    public static func artworkDim(logo: ResolvedLogoTone?, background: HeroBackgroundSample?) -> CGFloat {
        guard let logo, let background else { return artworkDim }
        return artworkDim(
            backgroundLuminance: background.luminance,
            separation: separation(logo: logo, background: background)
        )
    }

    public static func separation(logo: ResolvedLogoTone, background: HeroBackgroundSample) -> Double {
        separation(
            lumaGap: abs(logo.luminance - background.luminance),
            colorGap: logo.perceptualDistance(to: background),
            brightInk: logo.brightInk
        )
    }

    public static func artworkDim(backgroundLuminance: Double, separation: Double) -> CGFloat {
        artworkDim * brightnessScale(backgroundLuminance)
            + artworkDimBoost * CGFloat(1 - separation)
    }

    public static func separation(lumaGap: Double, colorGap: Double, brightInk: Double) -> Double {
        let selfContrast = min(1, brightInk / brightInkForSelfContrast)
        return min(1, max(
            selfContrast,
            max(
                lumaGap / dimLuminanceThreshold,
                colorGap / dimColorThreshold
            )
        ))
    }

    package static func brightnessScale(_ luminance: Double) -> CGFloat {
        let t = min(1, max(0, luminance / fullDimLuminance))
        let eased = t * t * (3 - 2 * t)
        return darkArtworkDimScale + (1 - darkArtworkDimScale) * CGFloat(eased)
    }
}

package enum ExtendedArtworkWash {
    static let footWash: CGFloat = 0.34
    static let washBias: CGFloat = 1.4
    /// Focus scaling puts edges between pixels. Overlap the reflection behind the picture so
    /// antialiasing cannot expose a hairline gap.
    package static let seamOverlap: CGFloat = 2
    static let sideSeamOverlap: CGFloat = 1

    package static let gradient = Gradient(
        stops: ArtworkGradientRamp.stops(
            peak: footWash,
            from: 0,
            to: 1,
            bias: washBias
        )
    )
}

public enum ArtworkGradientRamp {
    public static func eased(_ t: CGFloat, bias: CGFloat) -> CGFloat {
        let clamped = min(1, max(0, t))
        let s = clamped * clamped * (3 - 2 * clamped)
        return bias == 1 ? s : pow(s, bias)
    }

    public static func stops(
        peak: CGFloat,
        from start: CGFloat,
        to end: CGFloat,
        bias: CGFloat = 1,
        steps: Int = 7
    ) -> [Gradient.Stop] {
        guard steps > 0, end > start else {
            return [.init(color: .black.opacity(peak), location: min(1, max(0, end)))]
        }
        return (0...steps).map { step in
            let t = CGFloat(step) / CGFloat(steps)
            return Gradient.Stop(
                color: .black.opacity(peak * eased(t, bias: bias)),
                location: start + (end - start) * t
            )
        }
    }

    public static func fadingStops(
        peak: CGFloat,
        from start: CGFloat,
        to end: CGFloat,
        steps: Int = 7
    ) -> [Gradient.Stop] {
        guard steps > 0, end > start else {
            return [.init(color: .black.opacity(peak), location: min(1, max(0, start)))]
        }
        return (0...steps).map { step in
            let t = CGFloat(step) / CGFloat(steps)
            return Gradient.Stop(
                color: .black.opacity(peak * eased(1 - t, bias: 1)),
                location: start + (end - start) * t
            )
        }
    }
}
#endif
