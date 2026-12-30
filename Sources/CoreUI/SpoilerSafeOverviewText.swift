#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public struct SpoilerSafeOverviewText: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale
    private let overview: String?
    private let hidesSpoilers: Bool
    private let mode: SpoilerSettings.Mode
    private let lineCount: Int
    private let fontSize: CGFloat
    private let lineSpacing: CGFloat
    private let maxWidth: CGFloat?
    private let reservesSpace: Bool

    public init(
        overview: String?,
        hidesSpoilers: Bool,
        mode: SpoilerSettings.Mode,
        lineCount: Int = 3,
        fontSize: CGFloat = 22,
        lineSpacing: CGFloat = 2,
        maxWidth: CGFloat? = nil,
        reservesSpace: Bool = true
    ) {
        self.overview = overview
        self.hidesSpoilers = hidesSpoilers
        self.mode = mode
        self.lineCount = lineCount
        self.fontSize = fontSize
        self.lineSpacing = lineSpacing
        self.maxWidth = maxWidth
        self.reservesSpace = reservesSpace
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            if reservesSpace {
                Text(verbatim: layoutReservation)
                    .hidden()
                    .accessibilityHidden(true)
            }

            if hidesSpoilers {
                hiddenOverview
            } else if let overview {
                overviewText(overview)
            }
        }
        .font(.system(size: fontSize))
        .plozzForeground(.secondary)
        .lineSpacing(lineSpacing)
        .lineLimit(lineCount)
        .frame(maxWidth: maxWidth, alignment: .topLeading)
        .contentTransition(.opacity)
    }

    @ViewBuilder
    private func overviewText(_ overview: String) -> some View {
        #if os(tvOS)
        Text(overview.overviewWithoutLinks)
        #else
        Text(overview.overviewMarkdownWithLegibleLinks(
            textColor: palette.primaryText,
            accent: palette.accent
        ))
        #endif
    }

    private var layoutReservation: String {
        Array(repeating: "M", count: lineCount).joined(separator: "\n")
    }

    @ViewBuilder
    private var hiddenOverview: some View {
        switch mode {
        case .blur:
            if let overview {
                Text(verbatim: overview.overviewPlainText)
                    .blur(radius: 6)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(EpisodeColumnPresentation.hiddenOverviewLabel(locale: locale))
            } else {
                placeholderOverview
            }
        case .placeholder:
            placeholderOverview
        }
    }

    private var placeholderOverview: some View {
        Text(verbatim: Array(
            repeating: EpisodeColumnPresentation.hiddenOverviewLabel(locale: locale),
            count: lineCount
        ).joined(separator: "\n"))
        .redacted(reason: .placeholder)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(EpisodeColumnPresentation.hiddenOverviewLabel(locale: locale))
    }
}
#endif
