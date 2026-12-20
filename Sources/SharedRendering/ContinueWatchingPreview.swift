#if canImport(SwiftUI)
import SwiftUI
import CoreModels

/// All platforms use the same sample pictures, layout and captions, with
/// playback indicators supplied by the platform that renders the real card.
package struct ContinueWatchingPreview<Chrome: View>: View {
    let style: ContinueWatchingArtworkStyle
    private var layout: ContinueWatchingCardLayout { style.layout }
    let cornerRadius: CGFloat
    let playbackDetails: ContinueWatchingPlaybackDetails
    let showsCaptions: Bool
    let reduceTransparency: Bool
    let sizeForStyle: (ContinueWatchingArtworkStyle) -> CGSize
    let chrome: (CGFloat, CGFloat, CGFloat) -> Chrome

    private var usesProgressOnlyPortrait: Bool { layout == .portrait && playbackDetails == .progressOnly }

    package init(
        style: ContinueWatchingArtworkStyle, cornerRadius: CGFloat,
        playbackDetails: ContinueWatchingPlaybackDetails, showsCaptions: Bool, reduceTransparency: Bool,
        sizeForStyle: @escaping (ContinueWatchingArtworkStyle) -> CGSize,
        @ViewBuilder chrome: @escaping (CGFloat, CGFloat, CGFloat) -> Chrome
    ) {
        self.style = style
        self.cornerRadius = cornerRadius
        self.playbackDetails = playbackDetails
        self.showsCaptions = showsCaptions
        self.reduceTransparency = reduceTransparency
        self.sizeForStyle = sizeForStyle
        self.chrome = chrome
    }

    package var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let barHeight = max(3, height * 0.03)
            let captionHeight = barHeight * 2 + height * 0.025
            let gap = min(8, width * 0.05)
            let available = max(0, height - (showsCaptions ? captionHeight + gap : 0))
            let size = sizeForStyle(style)
            let scale = ContinueWatchingArtworkStyle.allCases.reduce(CGFloat.infinity) { scale, option in
                let artwork = sizeForStyle(option)
                return min(scale, min(width / artwork.width, available / artwork.height))
            }
            let cardWidth = size.width * scale
            let cardHeight = size.height * scale
            if scale > 0 {
                VStack(spacing: gap) {
                    card(width: cardWidth, height: cardHeight, chromeScale: scale)
                    if showsCaptions {
                        caption(width: cardWidth, barHeight: barHeight, spacing: height * 0.025)
                    }
                }
                .frame(width: width, height: height, alignment: .center)
            }
        }
    }

    private func card(width: CGFloat, height: CGFloat, chromeScale: CGFloat) -> some View {
        let radius = min(cornerRadius, width * 0.06)
        #if os(tvOS)
        // Keep miniature playback details legible at TV viewing distance.
        let chromeScale = chromeScale * 1.4
        #endif
        return ZStack {
            artwork(width: width, height: height)
                .frame(width: width, height: height)
            if style == .logoAndArtwork {
                wordmark(width: width)
                    .offset(y: -height * (1 - ContinueWatchingCardShape.mirrorLine) / 2)
            }
            chrome(width, height, chromeScale)
        }
        .fittingPortraitPlaybackReflection(layout == .portrait && playbackDetails == .detailed, scale: chromeScale)
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color(white: 0.5).opacity(0.3), lineWidth: 1)
        )
    }

    /// The word itself, rather than an invented title: a plausible one is read as
    /// *that* title's logo and leaves you wondering what it is, where "LOGO" is
    /// instantly understood as "whatever your logo is". Still lettering, which is
    /// the one unmistakable way to draw "a logo sits here".
    private static var logoPlaceholder: LocalizedStringResource {
        LocalizedStringResource(
            "continueWatchingArtwork.logoPlaceholder",
            defaultValue: "LOGO",
            comment: "Stand-in wordmark drawn inside the Continue Watching card preview, in place of a real title's logo."
        )
    }

    private func wordmark(width: CGFloat) -> some View {
        Text(Self.logoPlaceholder)
            .font(.system(size: width * 0.10, weight: .black))
            .tracking(width * 0.012)
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .shadow(color: .black.opacity(0.55), radius: width * 0.02, y: width * 0.006)
            .padding(.horizontal, width * 0.08)
    }

    @ViewBuilder
    private func artwork(width: CGFloat, height: CGFloat) -> some View {
        switch style {
        case .logoAndArtwork:
            ExtendedArtworkFill(picture: seriesPicture(width: width))
        case .portraitPosters:
            if usesProgressOnlyPortrait {
                posterPicture()
            } else {
                ExtendedArtworkFill(
                    picture: posterPicture(), artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
                    minimumReflectionShare: ContinueWatchingCardShape.portraitReflectionShare,
                    progressivelyBlursReflection: !reduceTransparency
                )
            }
        case .thumbnail:
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.86, green: 0.44, blue: 0.22),
                        Color(red: 0.52, green: 0.18, blue: 0.42)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Rectangle()
                    .fill(Color(red: 0.99, green: 0.82, blue: 0.60).opacity(0.65))
                    .frame(width: width * 0.23, height: height * 0.76)
                    .offset(x: -width * 0.26, y: -height * 0.12)
                PreviewPortraitSilhouette()
                    .fill(Color(red: 0.26, green: 0.16, blue: 0.30))
                    .frame(width: width * 0.38, height: height * 0.86)
                    .offset(x: -width * 0.08, y: height * 0.20)
                PreviewPortraitSilhouette()
                    .fill(Color(red: 0.12, green: 0.10, blue: 0.20))
                    .frame(width: width * 0.52, height: height * 1.18)
                    .offset(x: width * 0.35, y: height * 0.23)
            }
        }
    }

    private func posterPicture() -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.24, green: 0.52, blue: 0.62),
                        Color(red: 0.14, green: 0.28, blue: 0.44)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Circle()
                    .fill(Color(red: 0.87, green: 0.91, blue: 0.81).opacity(0.85))
                    .frame(width: width * 0.62, height: width * 0.62)
                    .offset(y: -height * 0.17)
                PreviewPortraitSilhouette()
                    .fill(Color(red: 0.10, green: 0.22, blue: 0.32))
                    .frame(width: width * 0.78, height: height * 0.56)
                    .offset(y: height * 0.03)
            }
            .frame(width: width, height: height)
        }
    }

    private func seriesPicture(width: CGFloat) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.10, green: 0.20, blue: 0.46),
                    Color(red: 0.38, green: 0.16, blue: 0.48)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color(red: 0.45, green: 0.72, blue: 1.0).opacity(0.38), .clear],
                center: .init(x: 0.5, y: 0.42),
                startRadius: 0,
                endRadius: width * 0.62
            )
            Ridge().fill(Color(red: 0.10, green: 0.14, blue: 0.30).opacity(0.55))
        }
    }

    private struct Ridge: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: 0, y: rect.height * 0.76))
                path.addLine(to: CGPoint(x: rect.width * 0.22, y: rect.height * 0.46))
                path.addLine(to: CGPoint(x: rect.width * 0.46, y: rect.height * 0.82))
                path.addLine(to: CGPoint(x: rect.width * 0.74, y: rect.height * 0.56))
                path.addLine(to: CGPoint(x: rect.width, y: rect.height * 0.80))
                path.addLine(to: CGPoint(x: rect.width, y: rect.height))
                path.addLine(to: CGPoint(x: 0, y: rect.height))
                path.closeSubpath()
            }.offsetBy(dx: rect.minX, dy: rect.minY)
        }
    }

    package struct PreviewPortraitSilhouette: Shape {
        package init() {}

        package func path(in rect: CGRect) -> Path {
            let height = min(rect.height, rect.width * 14 / 13)
            let width = height * 13 / 14
            var path = Path()
            path.addEllipse(in: CGRect(x: width * 0.34, y: 0, width: width * 0.32, height: height * 0.38))
            path.move(to: CGPoint(x: 0, y: height))
            path.addCurve(
                to: CGPoint(x: width * 0.40, y: height * 0.38),
                control1: CGPoint(x: 0, y: height * 0.52),
                control2: CGPoint(x: width * 0.36, y: height * 0.55)
            )
            path.addLine(to: CGPoint(x: width * 0.60, y: height * 0.38))
            path.addCurve(
                to: CGPoint(x: width, y: height),
                control1: CGPoint(x: width * 0.64, y: height * 0.55),
                control2: CGPoint(x: width, y: height * 0.52)
            )
            path.closeSubpath()
            return path.offsetBy(dx: rect.midX - width / 2, dy: rect.midY - height / 2)
        }
    }

    /// Optional title and detail lines, independent of artwork and playback chrome.
    private func caption(width: CGFloat, barHeight: CGFloat, spacing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            Capsule().fill(Color.primary.opacity(0.34))
                .frame(width: width * 0.58, height: barHeight)
            Capsule().fill(Color.primary.opacity(0.17))
                .frame(width: width * 0.34, height: barHeight)
        }
        .frame(width: width, alignment: .leading)
    }
}

#endif
