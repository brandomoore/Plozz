#if canImport(SwiftUI)
import SwiftUI
import CoreModels

private enum WatchIndicatorPreviewColors {
    static let bgTop = Color(red: 0.17, green: 0.17, blue: 0.19)
    static let bgBottom = Color(red: 0.10, green: 0.10, blue: 0.12)
    static let titleSecondary = Color.white.opacity(0.28)
    static let tileBorder = Color.white.opacity(0.12)
    static let progressTrack = Color.white.opacity(0.28)

    static let tileArt: [[Color]] = Array(
        repeating: [Color(white: 0.30), Color(white: 0.22)],
        count: 3
    )
}

private enum PreviewTileState {
    case finished
    case inProgress
    case new
}

private struct WatchIndicatorMini: View {
    let indicator: WatchStatusIndicator
    @Environment(\.plozzShowsUnwatchedEpisodeCount) private var showsEpisodeCount
    @Environment(\.plozzShowsProgressBars) private var showsProgressBars
    @Environment(\.plozzEpisodeCountBadgeStyle) private var episodeCountStyle

    private let states: [PreviewTileState] = [.finished, .inProgress, .new]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pad = max(10, h * 0.11)
            let titleGap = h * 0.08
            let barH = max(3, h * 0.035)
            let gap = max(6, w * 0.03)
            let rowH = max(0, h - pad * 2 - barH - titleGap)
            let contentW = max(0, w - pad * 2)
            let widthBoundTileW = max(0, (contentW - gap * 2) / 3)
            let tileW = min(rowH * (2.0 / 3.0), widthBoundTileW)
            let tileH = tileW * (3.0 / 2.0)
            let rowWidth = tileW * 3 + gap * 2

            VStack(alignment: .leading, spacing: titleGap) {
                HStack(spacing: rowWidth * 0.03) {
                    Capsule().fill(WatchIndicatorPreviewColors.titleSecondary)
                        .frame(width: rowWidth * 0.30, height: barH)
                    Capsule().fill(WatchIndicatorPreviewColors.titleSecondary)
                        .frame(width: rowWidth * 0.46, height: barH)
                }
                HStack(spacing: gap) {
                    ForEach(Array(states.enumerated()), id: \.offset) { index, state in
                        posterTile(state: state, artIndex: index, width: tileW, height: tileH)
                    }
                }
            }
            .frame(width: rowWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .padding(pad)
            .frame(width: w, height: h, alignment: .topLeading)
            .background(
                LinearGradient(
                    colors: [WatchIndicatorPreviewColors.bgTop, WatchIndicatorPreviewColors.bgBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }

    @ViewBuilder
    private func posterTile(state: PreviewTileState, artIndex: Int, width: CGFloat, height: CGFloat) -> some View {
        let corner = min(width, height) * 0.12
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(
                LinearGradient(
                    colors: WatchIndicatorPreviewColors.tileArt[artIndex],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(alignment: .topTrailing) { cornerMark(for: state, tileWidth: width) }
            .overlay(alignment: .bottom) { progressBar(for: state, tileWidth: width, tileHeight: height) }
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(WatchIndicatorPreviewColors.tileBorder, lineWidth: 1)
            )
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }

    @ViewBuilder
    private func cornerMark(for state: PreviewTileState, tileWidth: CGFloat) -> some View {
        switch (indicator, state) {
        case (_, .inProgress) where showsEpisodeCount:
            let size = tileWidth * 0.47
            MediaEpisodeCountBadge(
                count: 3, style: episodeCountStyle, size: size, cornerRadius: tileWidth * 0.12
            )
            .padding(episodeCountStyle == .floating ? MediaWatchIndicatorStyle.floatingInset(for: size) : 0)
        case (.watched, .finished):
            let d = tileWidth * 0.47
            MediaWatchedBadge(size: d)
                .padding(MediaWatchIndicatorStyle.floatingInset(for: d))
        case (.unwatched, .new):
            let s = tileWidth * 0.62
            MediaUnwatchedCorner(size: s)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func progressBar(for state: PreviewTileState, tileWidth: CGFloat, tileHeight: CGFloat) -> some View {
        if showsProgressBars, case .inProgress = state {
            let barH = max(3, tileHeight * 0.05)
            let inset = tileWidth * 0.12
            ZStack(alignment: .leading) {
                Capsule().fill(WatchIndicatorPreviewColors.progressTrack)
                Capsule().fill(PlozzMediaChrome.foreground(isFocused: false))
                    .frame(width: (tileWidth - inset * 2) * 0.55)
            }
            .frame(height: barH)
            .padding(.horizontal, inset)
            .padding(.bottom, inset)
        }
    }
}

public struct WatchStatusIndicatorSwatch: View {
    private let indicator: WatchStatusIndicator
    private let cornerRadius: CGFloat

    public init(indicator: WatchStatusIndicator, cornerRadius: CGFloat = 16) {
        self.indicator = indicator
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        WatchIndicatorMini(indicator: indicator)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color(white: 0.5).opacity(0.35), lineWidth: 1)
            )
    }
}
#endif
