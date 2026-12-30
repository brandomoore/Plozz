#if canImport(SwiftUI)
import CoreModels
import SwiftUI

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
        case inProgress(fraction: Double, remaining: String?)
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
                    Text(verbatim: duration ?? text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                } else {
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
