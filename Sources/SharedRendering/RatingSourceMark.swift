#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public extension EnvironmentValues {
    @Entry var personalRatingMenu: PersonalRatingMenu? = nil
    @Entry var supplementalRatings: [ExternalRating] = []
    @Entry var detailInformationRatings: [ExternalRating]? = nil
}

package extension HeaderRatingLimit {
    var label: Text {
        self == .unlimited ? Text("Unlimited") : Text(rawValue, format: .number)
    }
}

package struct HeaderRatingLimitPicker: View {
    @Binding private var selection: HeaderRatingLimit

    package init(selection: Binding<HeaderRatingLimit>) {
        _selection = selection
    }

    package var body: some View {
        Picker("Maximum ratings shown", selection: $selection) {
            ForEach(HeaderRatingLimit.allCases, id: \.self) { $0.label.tag($0) }
        }
    }
}

package enum RatingSourceMetrics {
    package static let regularSize: CGFloat = 20
    package static let iconToValue: CGFloat = 4
}

private extension EnvironmentValues {
    @Entry var collectsRatingMarks = false
    @Entry var revealsRatingScores = false
}

private struct RatingMarkPositions: PreferenceKey {
    struct Mark {
        let rating: ExternalRating
        let size: CGFloat
        let bounds: Anchor<CGRect>
        var foreground: Color = .primary
    }

    static var defaultValue: [String: Mark] { [:] }

    static func reduce(value: inout [String: Mark], nextValue: () -> [String: Mark]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

// Separate wrapped rows before their marks cross horizontally. The same path
// runs backwards on collapse, with no offset at either endpoint.
@Animatable
private struct RatingLineSeparation: GeometryEffect {
    var wrapped: CGFloat
    var iconSize: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        let remaining = 1 - wrapped
        let clearance = iconSize * 1.5 * (remaining - pow(remaining, 10))
        return ProjectionTransform(CGAffineTransform(translationX: 0, y: clearance))
    }
}

package extension View {
    /// Keep one visible mark per source above the rows as the header and preview trade places.
    func ratingDisclosureMotion(assets: Bundle) -> some View {
        environment(\.collectsRatingMarks, true)
            .overlayPreferenceValue(RatingMarkPositions.self) { positions in
                GeometryReader { proxy in
                    let firstLine = positions.values.map { proxy[$0.bounds].midY }.min() ?? 0
                    ForEach(positions.values.sorted { $0.rating.id < $1.rating.id }, id: \.rating.id) { mark in
                        let rect = proxy[mark.bounds]
                        RatingSourceMark(rating: mark.rating, size: mark.size, assets: assets) {
                            $0.foregroundStyle(.secondary)
                        }
                        .foregroundStyle(mark.foreground)
                        .frame(width: rect.width, height: rect.height)
                        .geometryGroup()
                        .modifier(RatingLineSeparation(wrapped: rect.midY > firstLine + 1 ? 1 : 0, iconSize: mark.size))
                        .position(x: rect.midX, y: rect.midY)
                        .transition(.opacity)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }

    /// Scores in this view slide out from behind their icons when they appear.
    func revealsRatingScores() -> some View {
        environment(\.revealsRatingScores, true)
    }

    func ratingScoreReveal(distance: CGFloat) -> some View {
        modifier(RatingScoreReveal(distance: distance))
    }
}

private struct RatingScoreReveal: ViewModifier {
    // Starts as the icons cover the last few percent of their glide.
    static let emerge = Animation.smooth(duration: 0.3).delay(0.26)

    let distance: CGFloat
    @Environment(\.revealsRatingScores) private var reveals
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        if reveals && !reduceMotion {
            content
                .offset(x: shown ? 0 : -distance)
                .opacity(shown ? 1 : 0)
                // Clip at the icon side so the score emerges from behind it.
                .mask { Rectangle().padding(.vertical, -distance) }
                .onAppear { withAnimation(Self.emerge) { shown = true } }
        } else {
            content
        }
    }
}

package struct UnavailableRatingSourcesLabel: View {
    package static let motion = Animation.timingCurve(0.35, 0, 0.22, 1, duration: 0.34)
    private static let scoreExit = 0.08
    /// Scores tuck away before the icons travel back, mirroring their entrance.
    package static let collapse = keepsScores ? motion : motion.delay(scoreExit)
    package static let reveal = AnyTransition.offset(y: -10).combined(with: .opacity)
    package static let scores = AnyTransition.asymmetric(
        insertion: .opacity,
        removal: .opacity.animation(.easeOut(duration: scoreExit))
    )

    let ratings: [ExternalRating]
    let assets: Bundle
    let expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(tvOS)
    @Environment(\.isFocused) private var focused
    @Environment(\.themePalette) private var palette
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
            HStack(spacing: 0) {
                Text("Unavailable")
                Spacer(minLength: 12)
                preview.fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Unavailable")
                preview
            }
        }
        #if os(tvOS)
        .transformPreference(RatingMarkPositions.self) { [focused, palette] marks in
            if focused {
                for id in marks.keys { marks[id]?.foreground = palette.onAccent }
            }
        }
        #endif
    }

    @ViewBuilder
    private var preview: some View {
        #if os(iOS)
        if !expanded { marks }
        #else
        if showsScores && ratings.isEmpty {
            Text("No ratings selected").foregroundStyle(.secondary)
        } else {
            marks
        }
        #endif
    }

    #if os(tvOS)
    // Apple TV has room to keep the enabled scores in the header in both states.
    private static let keepsScores = true
    #else
    private static let keepsScores = false
    #endif
    private var showsScores: Bool { Self.keepsScores || expanded }

    private var marks: some View {
        WrappingHStackLayout(spacing: size * 0.55, lineSpacing: 8) {
            ForEach(ratings) { rating in
                let label = showsScores ? Text("\(rating.displayName) rating \(rating.displayValue)") : name(for: rating)
                HStack(spacing: RatingSourceMetrics.iconToValue * size / RatingSourceMetrics.regularSize) {
                    RatingSourceMark(rating: rating, size: size, assets: assets) {
                        $0.foregroundStyle(.secondary)
                    }
                    if showsScores {
                        Text(verbatim: rating.displayValue)
                            #if os(macOS)
                            .font(.subheadline)
                            #elseif os(tvOS)
                            .font(.caption.weight(.medium)).monospacedDigit()
                            #endif
                            .ratingScoreReveal(distance: size * 0.5)
                            .transition(reduceMotion ? .identity : Self.scores)
                    }
                }
                .fixedSize(horizontal: rating.source != .provider, vertical: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                #if os(macOS)
                .help(label)
                #endif
            }
        }
        .environment(\.revealsRatingScores, !Self.keepsScores)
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
    @Environment(\.collectsRatingMarks) private var collectsMarks

    package init(rating: ExternalRating, size: CGFloat, assets: Bundle, showsProviderName: Bool = true,
                 styleCritic: (Image) -> Critic) {
        self.rating = rating
        self.size = size
        self.assets = assets
        self.showsProviderName = showsProviderName
        self.critic = styleCritic(Image(systemName: "quote.bubble.fill"))
    }

    package var body: some View {
        if collectsMarks {
            labeledMark.opacity(0)
                .anchorPreference(key: RatingMarkPositions.self, value: .bounds) {
                    [rating.id: .init(rating: rating, size: size, bounds: $0)]
                }
        } else {
            labeledMark
        }
    }

    private var labeledMark: some View {
        let icon = rating.icon
        return HStack(spacing: size * 0.2) {
            mark(icon)
            if showsProviderName {
                switch icon {
                case .metacriticUser, .alloCineUsers:
                    Text("Users", comment: "Short rating label for the audience score rather than the critics' score.")
                case .mdbListAverage:
                    Text("Avg", comment: "Short rating label for the unadjusted average rather than the blended score.")
                case .custom:
                    Text(verbatim: rating.displayName)
                        .font(.system(size: size * 0.65, weight: .semibold))
                        .minimumScaleFactor(0.5)
                default:
                    EmptyView()
                }
            }
        }
        .font(.system(size: size * 0.78, weight: .medium))
        .lineLimit(1)
    }

    @ViewBuilder
    private func mark(_ icon: RatingIcon) -> some View {
        switch icon {
        case .star, .custom:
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
        case .metacritic, .metacriticUser:
            ratingArtwork("MetacriticLogo", aspect: 1)
        case .mdbList, .mdbListAverage:
            ratingArtwork("MDBListLogo", aspect: 1)
        case .alloCineCritics, .alloCineUsers:
            ratingArtwork("AlloCineLogo", aspect: 1)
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
            ratingArtwork(palette.isLight ? "TVmazeLogo" : "TVmazeLogoOnDark", aspect: 1)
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
