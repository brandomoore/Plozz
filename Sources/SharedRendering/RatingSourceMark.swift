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
    let showsProviderName: Bool
    @Environment(\.themePalette) private var palette

    package init(score: ExternalRating, scale: CGFloat, showsProviderName: Bool = true) {
        self.score = score
        self.scale = scale
        self.showsProviderName = showsProviderName
    }

    package var body: some View {
        HStack(spacing: RatingSourceMetrics.iconToValue * scale) {
            RatingSourceMark(rating: score, size: RatingSourceMetrics.regularSize * scale, assets: .main,
                             showsProviderName: showsProviderName) {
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
    private let showsProviderName: Bool
    private let critic: Critic
    @Environment(\.themePalette) private var palette

    package init(rating: ExternalRating, size: CGFloat, assets: Bundle, showsProviderName: Bool = true,
                 styleCritic: (Image) -> Critic) {
        self.rating = rating
        self.size = size
        self.assets = assets
        self.showsProviderName = showsProviderName
        self.critic = styleCritic(Image(systemName: "quote.bubble.fill"))
    }

    package var body: some View {
        let icon = rating.icon
        switch icon {
        case .star, .custom:
            HStack(spacing: size * 0.2) {
                Image(systemName: "star.fill")
                    .font(.system(size: size * 0.8, weight: .semibold))
                    .foregroundStyle(Self.starGold)
                if icon == .custom && showsProviderName {
                    Text(verbatim: rating.displayName)
                        .font(.system(size: size * 0.65, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
            }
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
        case .metacritic, .metacriticUser:
            ratingArtwork("MetacriticLogo", aspect: 1)
                .overlay(alignment: .bottomTrailing) {
                    if icon == .metacriticUser { qualifier("person.fill") }
                }
        case .mdbList, .mdbListAverage:
            ratingArtwork("MDBListLogo", aspect: 1)
                .overlay(alignment: .bottomTrailing) {
                    if icon == .mdbListAverage { qualifier("chart.bar.fill") }
                }
        case .alloCineCritics, .alloCineUsers:
            ratingArtwork("AlloCineLogo", aspect: 1)
                .overlay(alignment: .bottomTrailing) {
                    if icon == .alloCineUsers { qualifier("person.fill") }
                }
        case .trakt:
            serviceArtwork("TraktLogo")
        case .myAnimeList:
            serviceArtwork("MyAnimeListLogo")
        case .simkl:
            serviceArtwork("SimklLogo")
        case .publicMetaDB:
            serviceArtwork("PublicMetaDBLogo")
        case .sensCritique:
            serviceArtwork("SensCritiqueLogo")
        case .betaSeries:
            serviceArtwork("BetaSeriesLogo")
        case .tvMaze:
            ratingArtwork("TVmazeLogo", aspect: 1)
                .background(.white, in: .rect(cornerRadius: size * 0.21))
        case .rogerEbert:
            monogram("RE", design: .serif, background: Color(red: 0.59, green: 0.12, blue: 0.16))
        case .whatsOn:
            monogram("WO", design: .rounded, background: Color(red: 0.17, green: 0.31, blue: 0.58))
        case .critic:
            critic.font(.system(size: size * 0.78, weight: .semibold))
        }
    }

    private func serviceArtwork(_ name: String) -> some View {
        ratingArtwork(name, aspect: 1)
            .clipShape(.rect(cornerRadius: size * 0.21))
    }

    private func monogram(_ initials: String, design: Font.Design, background: Color) -> some View {
        Text(verbatim: initials)
            .font(.system(size: size * 0.64, weight: .black, design: design))
            .foregroundStyle(.white)
            .frame(width: size * 1.28, height: size * 0.95)
            .background(background, in: .rect(cornerRadius: size * 0.21))
    }

    private func qualifier(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .foregroundStyle(.white)
            .frame(width: size * 0.36, height: size * 0.36)
            .frame(width: size * 0.62, height: size * 0.62)
            .background(.black, in: .circle)
            .overlay { Circle().strokeBorder(.white, lineWidth: size * 0.05) }
            .offset(x: size * 0.12, y: size * 0.08)
    }

    private func artwork(_ name: String) -> some View {
        Image(name, bundle: assets)
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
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
