#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public extension EnvironmentValues {
    @Entry var personalRatingMenu: PersonalRatingMenu? = nil
    @Entry var supplementalRatings: [ExternalRating] = []
    @Entry var detailInformationRatings: [ExternalRating]? = nil
}

package enum RatingSourceMetrics {
    package static let regularSize: CGFloat = 20
    package static let iconToValue: CGFloat = 4
}

#if os(macOS)
package struct MacHeroScore: View {
    let score: ExternalRating
    let scale: CGFloat
    @Environment(\.themePalette) private var palette

    package init(score: ExternalRating, scale: CGFloat) {
        self.score = score
        self.scale = scale
    }

    package var body: some View {
        HStack(spacing: RatingSourceMetrics.iconToValue * scale) {
            RatingSourceMark(rating: score, size: RatingSourceMetrics.regularSize * scale, assets: .main) {
                $0.foregroundStyle(palette.secondaryText)
            }
            Text(verbatim: score.displayValue)
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(score.displayName) rating \(score.displayValue)")
        .help(Text(verbatim: "\(score.displayName) \(score.displayValue)"))
    }
}
#endif

/// The app and CoreUI package ship the same rating catalog in different bundles.
/// Only the generic critic glyph needs the host's focus-aware foreground style.
package struct RatingSourceMark<Critic: View>: View {
    private let rating: ExternalRating
    private let size: CGFloat
    private let assets: Bundle
    private let critic: Critic
    @Environment(\.themePalette) private var palette

    package init(rating: ExternalRating, size: CGFloat, assets: Bundle, styleCritic: (Image) -> Critic) {
        self.rating = rating
        self.size = size
        self.assets = assets
        self.critic = styleCritic(Image(systemName: "quote.bubble.fill"))
    }

    package var body: some View {
        if let display = rating.providerDisplay, rating.source != .tmdb, rating.source != .letterboxd {
            Text(verbatim: display.name)
                .font(.system(size: size * 0.65, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        } else {
            brandedIcon
        }
    }

    @ViewBuilder
    private var brandedIcon: some View {
        switch rating.source.icon {
        case .star:
            Image(systemName: "star.fill")
                .font(.system(size: size * 0.8, weight: .semibold))
                .foregroundStyle(Self.starGold)
        case .letterboxd:
            ratingArtwork("LetterboxdDots", aspect: 2.7)
        case .anilist:
            // The palette can differ from system appearance, including on a focused tile.
            ratingArtwork(palette.isLight ? "AniListLogoOnLight" : "AniListLogoOnDark", aspect: 1.309)
        case .imdb:
            artwork("IMDbLogo")
                .frame(width: size * 1.83, height: size * 0.92)
        case .tmdb:
            artwork("TMDBPrimaryShortBlue")
                .frame(width: size * 1.75, height: size * 0.75)
        case .tomato:
            rating.freshness == .rotten
                ? ratingArtwork("RatingTomatoRotten", aspect: 1.029)
                : ratingArtwork("RatingTomatoFresh", aspect: 0.967)
        case .popcorn:
            let rotten = rating.freshness == .rotten
            let base = rotten ? "RatingPopcornRotten" : "RatingPopcornFresh"
            ratingArtwork(palette.isLight ? base + "OnLight" : base, aspect: rotten ? 1.331 : 0.754)
        case .metacritic:
            Text(String(Int(rating.value.rounded())))
                .font(.system(size: size * 0.75, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .frame(width: size * 1.42, height: size * 1.42)
                .background(metacriticColor, in: RoundedRectangle(cornerRadius: size / 4, style: .continuous))
        case .critic:
            critic.font(.system(size: size * 0.78, weight: .semibold))
        }
    }

    private func artwork(_ name: String) -> some View {
        Image(name, bundle: assets)
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
    }

    /// Hold the geometric mean constant to give the tall and tipped tubs equal
    /// optical weight without adding empty space between the artwork and score.
    private func ratingArtwork(_ name: String, aspect: CGFloat) -> some View {
        let mass = size * 0.95
        return artwork(name)
            .frame(width: mass * sqrt(aspect), height: mass / sqrt(aspect))
    }

    private var metacriticColor: Color {
        if rating.value >= 61 { return Color(red: 0.40, green: 0.73, blue: 0.27) }
        if rating.value >= 40 { return Color(red: 1.0, green: 0.80, blue: 0.0) }
        return Color(red: 0.98, green: 0.27, blue: 0.20)
    }

    private static var starGold: Color { Color(red: 0.96, green: 0.77, blue: 0.13) }
}
#endif
