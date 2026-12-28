import SwiftUI

public struct NoStreamsButtonLabel: View {
    let isLoading: Bool
    let onLight: Bool
    let fitsAvailableWidth: Bool

    public init(isLoading: Bool, onLight: Bool, fitsAvailableWidth: Bool = false) {
        self.isLoading = isLoading
        self.onLight = onLight
        self.fitsAvailableWidth = fitsAvailableWidth
    }

    public var body: some View {
        HStack(spacing: 8) {
            Group {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(onLight ? .black : .white)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .frame(width: 20, height: 20)
            Text("No streams found")
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .fixedSize(horizontal: !fitsAvailableWidth, vertical: true)
        .accessibilityHint("Try again")
    }
}

/// The inner content of a Play/Resume button: a play glyph followed by either the
/// resume form (`▶  [progress bar]  … left`) when the item is partially watched,
/// or the plain `▶  title` otherwise.
///
/// This is the single source of truth for how the resume affordance looks, so the
/// item-detail hero and the Home hero render it identically. The glyph and text
/// inherit the ambient `.font`, so each caller keeps its own type scale; the
/// progress bar is a fixed size.
public struct PlayResumeButtonLabel: View {
    /// How much of the resume trailing (`S5 E12 • 43m`) to show. Callers can offer
    /// the same button in decreasing widths (inside a `ViewThatFits`) so the row
    /// shrinks the Play pill before wrapping: full → season/episode only (drop the
    /// remaining time) → hidden (progress bar only). The bar always stays.
    public enum ResumeTrailingStyle: Sendable {
        case full
        case seasonEpisodeOnly
        case hidden
    }

    /// Plain-form label shown when the item has no resumable progress (e.g. "Play").
    public let title: LocalizedStringResource
    /// In-progress fraction; a value in `0..<1` (together with `remainingText`)
    /// switches the label to the resume form. `nil`/`0`/`1` shows the plain title.
    public let progress: Double?
    /// Remaining-time text (e.g. "20m") shown after the bar in the resume form.
    public let remainingText: String?
    /// The episode the button will play, as `S{n} E{m}` — appended to the plain
    /// title ("Play S21 E8") and prefixed to the resume trailing ("S5 E12 • 43m").
    /// `nil` for movies/series, which keep their plain label.
    public var seasonEpisodeText: String?
    /// Whether the label sits on a light background, forwarded to the progress bar.
    public let onLight: Bool
    public var spacing: CGFloat
    public var capsuleWidth: CGFloat
    /// Height of the resume progress bar inside the button.
    ///
    /// `nil` — the default — sizes it from the reader's text size, on the same
    /// damped curve the Continue Watching chip's bar uses (see
    /// ``PlozzMetrics/resumeChipBarHeight``), so the gauge keeps its proportion
    /// to the button's label instead of staying a 6pt hairline under 30pt type.
    /// A caller with its own tuned value still passes one.
    public var barHeight: CGFloat?
    /// How much of the resume trailing text to render. Defaults to `.full`; a
    /// width-constrained caller can request a shorter form to avoid wrapping.
    public var resumeTrailingStyle: ResumeTrailingStyle
    public var isPlaceholder: Bool
    /// Keeps the placeholder's footprint while revealing the ready label.
    public var crossfadesPlaceholder: Bool
    public var isLoading: Bool
    public var separatesEpisodeText: Bool
    public var wrapsText: Bool
    public var systemImage: String

    /// Supplies the default bar height, which tracks the reader's text size.
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        title: LocalizedStringResource,
        progress: Double?,
        remainingText: String?,
        seasonEpisodeText: String? = nil,
        onLight: Bool,
        spacing: CGFloat = 16,
        capsuleWidth: CGFloat = 75,
        barHeight: CGFloat? = nil,
        resumeTrailingStyle: ResumeTrailingStyle = .full,
        isPlaceholder: Bool = false,
        crossfadesPlaceholder: Bool = false,
        isLoading: Bool = false,
        separatesEpisodeText: Bool = false,
        wrapsText: Bool = false,
        systemImage: String = "play.fill"
    ) {
        self.title = title
        self.progress = progress
        self.remainingText = remainingText
        self.seasonEpisodeText = seasonEpisodeText
        self.onLight = onLight
        self.spacing = spacing
        self.capsuleWidth = capsuleWidth
        self.barHeight = barHeight
        self.resumeTrailingStyle = resumeTrailingStyle
        self.isPlaceholder = isPlaceholder
        self.crossfadesPlaceholder = crossfadesPlaceholder
        self.isLoading = isLoading
        self.separatesEpisodeText = separatesEpisodeText
        self.wrapsText = wrapsText
        self.systemImage = systemImage
    }

    /// The in-progress fraction that switches the label to the resume form: a
    /// value strictly between 0 and 1, paired with a remaining-time string. (Even
    /// when the trailing text is hidden for width, the presence of `remainingText`
    /// is what marks the item as genuinely resumable.)
    private var resumeProgress: Double? {
        guard let progress, progress > 0, progress < 1, remainingText != nil else { return nil }
        return progress
    }

    /// The resume trailing string for the current width style: `S5 E12 • 43m`,
    /// `S5 E12`, or `nil` (bar only).
    private var resumeTrailing: String? {
        switch resumeTrailingStyle {
        case .hidden:
            return nil
        case .seasonEpisodeOnly:
            return seasonEpisodeText ?? remainingText
        case .full:
            if let seasonEpisodeText, let remainingText {
                return "\(seasonEpisodeText) • \(remainingText)"
            }
            return remainingText ?? seasonEpisodeText
        }
    }

    /// The plain (non-resume) label: the base title with the season/episode appended
    /// when present — "Play S21 E8" — else just the base title ("Play").
    ///
    /// Composed as `Text` rather than an interpolated `String`: the base title is
    /// localized copy while "S21 E8" is generated content, so joining them as a
    /// String would drop the title's localization on the floor.
    private var plainTitle: Text {
        guard let seasonEpisodeText else { return Text(title) }
        let separator = separatesEpisodeText ? " · " : " "
        return Text(title) + Text(verbatim: separator + seasonEpisodeText)
    }

    public var body: some View {
        ZStack(alignment: .leading) {
            Text(title).lineLimit(1).hidden().frame(width: 0).accessibilityHidden(true)
            if crossfadesPlaceholder {
                resolvedContent
                    .opacity(isPlaceholder ? 0 : 1)
                    .accessibilityHidden(isPlaceholder)
                    .overlay(alignment: .leading) {
                        placeholderContent
                            .opacity(isPlaceholder ? 1 : 0)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(title))
                            .accessibilityHidden(!isPlaceholder)
                    }
            } else if isPlaceholder {
                placeholderContent
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(title))
            } else {
                resolvedContent
            }
        }
        // The label changes from "Play" to "Resume · 43m" when the detail data
        // lands; crossfade it instead of letting the words snap.
        .contentTransition(.opacity)
        .transaction(value: isPlaceholder) { transaction in
            guard crossfadesPlaceholder else { return }
            // Resolution also changes the title; its existing animation must not
            // override the shorter placeholder transition.
            transaction.animation = reduceMotion ? nil : .easeInOut(duration: 0.15)
            transaction.disablesAnimations = true
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: transitionKey)
    }

    private var transitionKey: String {
        "\(String(describing: title))|\(isPlaceholder)|\(isLoading)"
            + "|\(resumeTrailing ?? "")|\(resumeProgress != nil)|\(seasonEpisodeText ?? "")"
    }

    private var placeholderContent: some View {
        HStack(spacing: spacing) {
            playIcon
            Text(title)
                .lineLimit(1)
                .hidden()
                .padding(.trailing, crossfadesPlaceholder ? 0 : capsuleWidth)
                .overlay {
                    Capsule()
                        .fill(onLight ? Color.black.opacity(0.18) : Color.white.opacity(0.18))
                        .frame(height: barHeight ?? metrics.heroProgressBarHeight)
                }
        }
    }

    @ViewBuilder
    private var resolvedContent: some View {
        if wrapsText {
            resolvedStack
        } else {
            // Let the action row select a fitting candidate before any text is shortened.
            resolvedStack.fixedSize(horizontal: true, vertical: false)
        }
    }

    private var resolvedStack: some View {
        HStack(spacing: spacing) {
            playIcon
            if let resumeProgress {
                ResumeProgressCapsule(
                    progress: resumeProgress,
                    onLight: onLight,
                    width: capsuleWidth,
                    height: barHeight ?? metrics.heroProgressBarHeight,
                    flexesToFitRow: wrapsText
                )
                if let resumeTrailing {
                    Text(resumeTrailing)
                        .lineLimit(wrapsText ? nil : 1)
                        .fixedSize(horizontal: false, vertical: wrapsText)
                        .layoutPriority(wrapsText ? 1 : 0)
                }
            } else {
                plainTitle
                    .lineLimit(wrapsText ? nil : 1)
                    .fixedSize(horizontal: false, vertical: wrapsText)
            }
        }
    }

    private var playIcon: some View {
        ActionProgressIcon(systemName: systemImage, isLoading: isLoading, onLight: onLight)
    }
}
