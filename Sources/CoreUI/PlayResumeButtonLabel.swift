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

public struct PlayResumeButtonLabel: View {
    public enum ResumeTrailingStyle: Sendable {
        case full
        case seasonEpisodeOnly
        case hidden
    }

    public let title: LocalizedStringResource
    public let progress: Double?
    public let remainingText: String?
    public var seasonEpisodeText: String?
    public let onLight: Bool
    public var spacing: CGFloat
    public var capsuleWidth: CGFloat
    public var barHeight: CGFloat?
    public var resumeTrailingStyle: ResumeTrailingStyle
    public var isPlaceholder: Bool
    public var crossfadesPlaceholder: Bool
    public var isLoading: Bool
    public var separatesEpisodeText: Bool
    public var wrapsText: Bool
    public var systemImage: String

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

    private var resumeProgress: Double? {
        guard let progress, progress > 0, progress < 1, remainingText != nil else { return nil }
        return progress
    }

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
        .contentTransition(.opacity)
        .transaction(value: isPlaceholder) { transaction in
            guard crossfadesPlaceholder else { return }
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
