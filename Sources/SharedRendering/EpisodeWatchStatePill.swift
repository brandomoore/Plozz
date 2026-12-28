#if canImport(SwiftUI)
import CoreModels
import SwiftUI

/// The shared watch-state chip shown over an episode thumbnail on both iOS and
/// tvOS detail pages. It renders the same three states everywhere so the
/// resume affordance is consistent across platforms:
///  - **in progress** → `▶ [progress bar] 12m` (reusing ``ResumeProgressCapsule``,
///    the exact bar used inside the hero Play/Resume button),
///  - **watched** → a checkmark,
///  - **not started** → the plain runtime (e.g. `52m`).
///
/// The `showsRuntimeWhenIdle` / `showsWatched` flags let a platform opt out of
/// the idle/watched forms: tvOS keeps its own corner watched badge and shows the
/// chip only while an episode is in progress, whereas iOS uses the chip for all
/// three states. When there's nothing to show the view renders empty (no chip).
public struct EpisodeWatchStatePill: View {
    private let item: MediaItem
    private let showsRuntimeWhenIdle: Bool
    private let showsWatched: Bool
    private let showsBackground: Bool
    private let barWidth: CGFloat
    private let barHeight: CGFloat
    private let playGlyphHeight: CGFloat?
    private let detailText: String?
    private let showsPlayGlyphWhenIdle: Bool
    private let spacing: CGFloat
    private var fittingFontSize: CGFloat?
    private var keepsFittingTextOnOneLine = false
    private var minimumFittingBarWidth: CGFloat?

    @Environment(\.plozzChromeIsFocused) private var isFocused
    @Environment(\.plozzShowsProgressBars) private var showsProgressBars

    /// - Parameters:
    ///   - detailText: a short qualifier shown immediately before the duration
    ///     (e.g. `S4 E1`), joined with `·`. Continue Watching uses it so a card
    ///     whose artwork is the *show* still says which episode you are on.
    ///   - showsPlayGlyphWhenIdle: draws the play glyph on the not-started form
    ///     too. An unstarted episode has no progress to draw, so the bar is
    ///     omitted and the glyph alone carries "this resumes".
    public init(
        item: MediaItem,
        showsRuntimeWhenIdle: Bool = true,
        showsWatched: Bool = true,
        showsBackground: Bool = true,
        barWidth: CGFloat = 54,
        barHeight: CGFloat = 5,
        playGlyphHeight: CGFloat? = nil,
        detailText: String? = nil,
        showsPlayGlyphWhenIdle: Bool = false,
        spacing: CGFloat = 8
    ) {
        self.item = item
        self.showsRuntimeWhenIdle = showsRuntimeWhenIdle
        self.showsWatched = showsWatched
        self.showsBackground = showsBackground
        self.barWidth = barWidth
        self.barHeight = barHeight
        self.playGlyphHeight = playGlyphHeight
        self.detailText = detailText
        self.showsPlayGlyphWhenIdle = showsPlayGlyphWhenIdle
        self.spacing = spacing
    }

    package func fittingText(
        size: CGFloat?, singleLine: Bool = false, minimumBarWidth: CGFloat? = nil
    ) -> Self {
        var result = self
        result.fittingFontSize = size
        result.keepsFittingTextOnOneLine = singleLine
        result.minimumFittingBarWidth = minimumBarWidth
        return result
    }

    private enum State {
        case watched
        /// `remaining` is optional: an item can be resumable without a known
        /// runtime (some providers omit it, and a series-level entry has none), and
        /// the glyph + bar are the useful part. Requiring the label meant those
        /// items lost the whole chip and fell back to the plain full-width bar, so
        /// Continue Watching showed two different treatments side by side.
        case inProgress(fraction: Double, remaining: String?)
        /// Not started. The duration is optional so a provider that reports no
        /// runtime can still show a `detailText`-only chip — without it a Continue
        /// Watching card, which has no caption to fall back on, would say nothing
        /// at all about which episode it is.
        case runtime(String?)
    }

    private var state: State? {
        if showsWatched, item.isPlayed {
            return .watched
        }
        if let fraction = item.resumeProgressFraction {
            return .inProgress(fraction: fraction, remaining: item.resumeRemainingText)
        }
        if showsRuntimeWhenIdle, let runtime = item.runtime?.runtimeBadgeText {
            return .runtime(runtime)
        }
        if showsPlayGlyphWhenIdle, detailText?.isEmpty == false {
            return .runtime(nil)
        }
        return nil
    }

    public var body: some View {
        if let state {
            content(for: state)
                .foregroundStyle(PlozzMediaChrome.foreground(isFocused: isFocused))
                .lineLimit(1)
                // Flat. Legibility is the scrim's job (`MediaArtworkChromeScrim`);
                // a shadow here made the chip read as a sticker on the artwork
                // rather than part of it.
                .modifier(
                    PillBackground(enabled: showsBackground)
                )
        }
    }

    @ViewBuilder
    private func content(for state: State) -> some View {
        switch state {
        case .watched:
            Image(systemName: "checkmark")
                .fontWeight(.bold)
                .accessibilityLabel("Watched")
        case let .inProgress(fraction, remaining):
            playbackContent(fraction: fraction, text: joined(remaining), showsPlay: true, duration: remaining)
            .accessibilityLabel(
                remaining.map { Text("\($0) left") }
                    ?? Text(
                        "Partly watched",
                        comment: """
                            Accessibility label for the progress chip on a partly \
                            watched card, used when the remaining time is unknown. \
                            Describes watch state, not a command.
                            """
                    )
            )
        case let .runtime(text):
            // Nothing has been watched, so there is no progress to draw. Omitting
            // the bar rather than drawing an empty one keeps the chip honest — an
            // unstarted episode showing a 0% bar reads as a stalled download.
            if let label = joined(text) {
                playbackContent(fraction: nil, text: label, showsPlay: showsPlayGlyphWhenIdle, duration: text)
            }
        }
    }

    @ViewBuilder
    private func playbackContent(fraction: Double?, text: String?, showsPlay: Bool, duration: String?) -> some View {
        if let fittingFontSize, let text {
            ViewThatFits(in: .horizontal) {
                playbackRow(fraction: fraction, text: text, showsPlay: showsPlay)
                    .fixedSize(horizontal: true, vertical: true)
                if showsPlay {
                    playbackRow(fraction: fraction, text: text, showsPlay: false)
                        .fixedSize(horizontal: true, vertical: true)
                }
                if showsProgressBars, fraction != nil, let minimumFittingBarWidth {
                    playbackRow(
                        fraction: fraction, text: text, showsPlay: false,
                        progressWidth: minimumFittingBarWidth
                    )
                    .fixedSize(horizontal: true, vertical: true)
                }
                Text(verbatim: text)
                    .fixedSize(horizontal: true, vertical: true)
                if keepsFittingTextOnOneLine {
                    // The player's fixed-height posters prioritize time over the episode qualifier.
                    Text(verbatim: duration ?? text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                } else {
                    // Decorations yield before text wraps or becomes smaller.
                    Text(verbatim: text)
                        .font(.system(size: fittingFontSize * 0.85, weight: .semibold))
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .minimumScaleFactor(1)
        } else {
            playbackRow(fraction: fraction, text: text, showsPlay: showsPlay)
        }
    }

    private func playbackRow(
        fraction: Double?, text: String?, showsPlay: Bool, progressWidth: CGFloat? = nil
    ) -> some View {
        HStack(spacing: spacing) {
            if showsPlay { playGlyph }
            if showsProgressBars, let fraction {
                ResumeProgressCapsule(
                    progress: fraction, onLight: false,
                    width: progressWidth ?? barWidth, height: barHeight, flexesToFitRow: fittingFontSize == nil
                )
                .layoutPriority(0)
            }
            if let text {
                Text(verbatim: text).layoutPriority(1)
            }
        }
    }

    /// `detailText` and a duration as one dotted run — "S4 E1 · 22m" — dropping
    /// either side when it is absent.
    private func joined(_ duration: String?) -> String? {  // l10n:content — joins a hand-built S/E designation with a formatted duration
        let parts = [detailText, duration].compactMap { $0 }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var playGlyph: some View {
        if let playGlyphHeight {
            Image(systemName: "play.fill")
                .resizable()
                .scaledToFit()
                .frame(height: playGlyphHeight)
        } else {
            Image(systemName: "play.fill")
        }
    }
}

/// Wraps pill content in the optional dark capsule. When disabled the pill has
/// no background at all — legibility comes from the host image's dark scrim plus
/// the text shadow — matching the "no solid background behind text" rule.
private struct PillBackground: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.5), in: Capsule())
        } else {
            content
        }
    }
}
#endif
