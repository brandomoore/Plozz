#if canImport(SwiftUI)
import CoreModels
import SwiftUI

package enum RatingSourceMetrics {
    package static let regularSize: CGFloat = 20
    package static let iconToValue: CGFloat = 4
}

package struct UnavailableRatingSourcesLabel: View {
    package static let motion = Animation.smooth(duration: 0.4)
    package static let reveal = AnyTransition.offset(y: -10).combined(with: .opacity)

    let ratings: [ExternalRating]
    let assets: Bundle
    let expanded: Bool
    #if os(tvOS)
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 24
    #else
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 16
    #endif

    package init(ratings: [ExternalRating], assets: Bundle, expanded: Bool) {
        self.ratings = ratings
        self.assets = assets
        self.expanded = expanded
    }

    package var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text("Unavailable")
                Spacer(minLength: 0)
                if !expanded { marks.fixedSize().transition(.scale(scale: 0.92, anchor: .trailing).combined(with: .opacity)) }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Unavailable")
                if !expanded { marks.transition(.scale(scale: 0.92, anchor: .leading).combined(with: .opacity)) }
            }
        }
    }

    private var marks: some View {
        WrappingHStackLayout(spacing: size * 0.55, lineSpacing: 8) {
            ForEach(ratings) { rating in
                RatingSourceMark(rating: rating, size: size, assets: assets) {
                    $0.foregroundStyle(.secondary)
                }
                .accessibilityLabel(name(for: rating))
                #if os(macOS)
                .help(name(for: rating))
                #endif
            }
        }
    }

    private func name(for rating: ExternalRating) -> Text {
        switch rating.source {
        case .community: Text("Community")
        case .critic: Text("Critics")
        default: Text(verbatim: rating.displayName)
        }
    }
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
        if let display = rating.providerDisplay, rating.source != .tmdb,
           rating.source != .letterboxd, rating.source != .metacritic {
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
            ratingArtwork("MetacriticLogo", aspect: 1)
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

    private static var starGold: Color { Color(red: 0.96, green: 0.77, blue: 0.13) }
}
#endif
