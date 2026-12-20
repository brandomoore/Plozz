#if canImport(SwiftUI)
import CoreModels
import SwiftUI

package enum NativePosterIndicatorLayer: Equatable, Sendable {
    case combined, background, foreground
}

private struct NativePosterIndicatorLayerKey: EnvironmentKey {
    static let defaultValue = NativePosterIndicatorLayer.combined
}

extension EnvironmentValues {
    package var nativePosterIndicatorLayer: NativePosterIndicatorLayer {
        get { self[NativePosterIndicatorLayerKey.self] }
        set { self[NativePosterIndicatorLayerKey.self] = newValue }
    }
}

public enum MediaWatchIndicatorStyle {
    package static let posterWidth: CGFloat = 280
    package static let badgeSize: CGFloat = 42
    package static let flagSize: CGFloat = 56

    /// The badge and flag fill. Fixed sRGB values rather than system colours so
    /// the mark looks the same in every theme and appearance.
    public static func fill(_ color: WatchIndicatorColor) -> Color {
        switch color {
        case .white: .white
        case .blue: Color(red: 0.04, green: 0.52, blue: 1.0)
        case .green: Color(red: 0.19, green: 0.78, blue: 0.35)
        case .yellow: Color(red: 1.0, green: 0.80, blue: 0.0)
        case .orange: Color(red: 1.0, green: 0.58, blue: 0.0)
        case .red: Color(red: 1.0, green: 0.23, blue: 0.19)
        case .pink: Color(red: 1.0, green: 0.18, blue: 0.53)
        case .purple: Color(red: 0.69, green: 0.32, blue: 0.87)
        }
    }

    /// The check glyph over `fill(_:)`: dark on the light fills, white otherwise.
    public static func foreground(_ color: WatchIndicatorColor) -> Color {
        switch color {
        case .white, .yellow, .orange, .green: Color(white: 0.13)
        case .blue, .red, .pink, .purple: .white
        }
    }

    package static let edge = Color.white.opacity(0.32)
    package static let countFill = Color(white: 0.08).opacity(0.88)
    package static let countForeground = Color.white
    package static let countEdge = Color.white.opacity(0.18)

    package static func floatingInset(for size: CGFloat) -> CGFloat {
        16 * size / MediaWatchIndicatorStyle.badgeSize
    }
}

package struct MediaWatchedBadge: View {
    let size: CGFloat
    @Environment(\.plozzWatchIndicatorColor) private var color
    private var scale: CGFloat { size / MediaWatchIndicatorStyle.badgeSize }

    package init(size: CGFloat) { self.size = size }

    package var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: size * 0.53, weight: .bold))
            .foregroundStyle(MediaWatchIndicatorStyle.foreground(color))
            .frame(width: size, height: size)
            .background(Circle().fill(MediaWatchIndicatorStyle.fill(color)))
            .overlay(Circle().stroke(MediaWatchIndicatorStyle.edge, lineWidth: scale))
            .shadow(color: .black.opacity(0.2), radius: 3 * scale, y: scale)
    }
}

package struct MediaUnwatchedCorner: View {
    let size: CGFloat
    @Environment(\.plozzWatchIndicatorColor) private var color
    private var scale: CGFloat { size / MediaWatchIndicatorStyle.flagSize }

    package init(size: CGFloat) { self.size = size }

    package var body: some View {
        TopTrailingCornerFlag()
            .fill(MediaWatchIndicatorStyle.fill(color))
            .shadow(color: .black.opacity(0.28), radius: 8 * scale)
            .overlay {
                TopTrailingCornerFlagEdge().stroke(.black.opacity(0.3), lineWidth: scale)
            }
            .frame(width: size, height: size)
    }
}

package struct MediaEpisodeCountBadge: View {
    let count: Int
    let style: EpisodeCountBadgeStyle
    let size: CGFloat
    let cornerRadius: CGFloat
    @Environment(\.nativePosterIndicatorLayer) private var nativeIndicatorLayer
    private var scale: CGFloat { size / MediaWatchIndicatorStyle.badgeSize }

    package init(count: Int, style: EpisodeCountBadgeStyle, size: CGFloat, cornerRadius: CGFloat) {
        self.count = count
        self.style = style
        self.size = size
        self.cornerRadius = cornerRadius
    }

    private var digits: some View {
        Text(count, format: .number.grouping(.never))
            .font(.system(size: 24 * scale, weight: .bold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(MediaWatchIndicatorStyle.countForeground)
    }

    @ViewBuilder package var body: some View {
        switch style {
        case .floating:
            if nativeIndicatorLayer != .background {
                digits
                    .padding(.horizontal, 12 * scale)
                    .frame(minWidth: size, minHeight: size)
                    .background(RoundedRectangle(cornerRadius: 11 * scale).fill(MediaWatchIndicatorStyle.countFill))
                    .overlay {
                        RoundedRectangle(cornerRadius: 11 * scale)
                            .stroke(MediaWatchIndicatorStyle.countEdge, lineWidth: scale)
                    }
                    .shadow(color: .black.opacity(0.2), radius: 3 * scale, y: scale)
            }
        case .attached:
            let height = 52 * scale
            let width = max(48, 24 + CGFloat(String(count).count) * 16) * scale
            let radius = min(cornerRadius, height / 2)
            digits
                .opacity(nativeIndicatorLayer == .background ? 0 : 1)
                .padding(.horizontal, 12 * scale)
                .frame(maxWidth: width, minHeight: height, maxHeight: height)
                // Only the inner corner is rounded; the artwork clips the outer corner and shadow.
                .background {
                    if nativeIndicatorLayer != .foreground {
                        UnevenRoundedRectangle(
                            topLeadingRadius: 0, bottomLeadingRadius: radius,
                            bottomTrailingRadius: 0, topTrailingRadius: 0, style: .circular
                        )
                        .fill(MediaWatchIndicatorStyle.countFill)
                        .shadow(color: .black.opacity(0.28), radius: 8 * scale)
                        .overlay {
                            TopTrailingCurvedCornerEdge(radius: radius)
                                .stroke(MediaWatchIndicatorStyle.countEdge, lineWidth: scale)
                        }
                    }
                }
        }
    }
}

/// The playback and request facts a card's indicators draw from — scalars lifted out
/// of `MediaItem` so a card's comparison surface is bounded by what it shows.
/// See ``MediaCardPlaybackIndicators``'s stored property for the measurements.
public struct MediaPlaybackIndicatorState: Equatable, Sendable {
    public let kind: MediaItemKind
    public let isPlayed: Bool
    public let playedPercentage: Double?
    public let unwatchedEpisodeCount: Int?
    public let resumePosition: Double?
    /// Ownership and request availability are separate: a pending request is
    /// still unowned, but must invalidate the snapshot to replace the plus.
    public let isNotInLibrary: Bool
    private let availability: MediaAvailabilityStatus?

    public init(_ item: MediaItem) {
        kind = item.kind
        isPlayed = item.isPlayed
        let showsPlaybackProgress = item.hasVisiblePlaybackProgress
        playedPercentage = showsPlaybackProgress ? item.playedPercentage ?? item.resumeProgressFraction : nil
        unwatchedEpisodeCount = item.unwatchedEpisodeCount
        resumePosition = showsPlaybackProgress ? item.resumePosition : nil
        // Same shared classifier the corner mark and the detail page use, so a card
        // and its page can't disagree. Cards judge the item alone (no index work in
        // a card path), which is exactly `identitySources: []`.
        isNotInLibrary = TitleClassifier.isNotOwnedForBadge(item)
        availability = item.availability
    }

    public func episodeCountAccessibilityLabel(enabled: Bool, hidesStatus: Bool) -> LocalizedStringResource? {
        guard let count = MediaPlaybackIndicatorPresentation.episodeCount(
            for: self, enabled: enabled, hidesStatus: hidesStatus
        ) else { return nil }
        return LocalizedStringResource("Unwatched episodes: \(count)")
    }

    public func visibleLibraryMark(hidesStatus: Bool, seerConnected: Bool) -> MediaLibraryMark? {
        switch MediaPlaybackIndicatorPresentation.status(for: self, hidesStatus: hidesStatus, indicator: .hidden,
                                                        showsEpisodeCount: false, seerConnected: seerConnected) {
        case let .library(mark): mark
        default: nil
        }
    }

    /// The corner mark this card should wear, if any. Shares
    /// ``MediaLibraryMark/mark(for:seerConnected:)`` without needing the full item.
    package func libraryMark(seerConnected: Bool) -> MediaLibraryMark? {
        MediaLibraryMark.mark(
            isNotInLibrary: isNotInLibrary,
            availability: availability,
            seerConnected: seerConnected
        )
    }
}

package enum MediaPlaybackIndicatorPresentation {
    package enum Status: Equatable {
        case library(MediaLibraryMark), episodeCount(Int), watched, unwatched
    }

    package static func showsWatchStatus(for kind: MediaItemKind) -> Bool {
        kind != .folder && kind != .collection && kind != .playlist
    }

    package static func status(
        for item: MediaPlaybackIndicatorState, hidesStatus: Bool, indicator: WatchStatusIndicator,
        showsEpisodeCount: Bool, seerConnected: Bool
    ) -> Status? {
        guard !hidesStatus, showsWatchStatus(for: item.kind) else { return nil }
        if let mark = item.libraryMark(seerConnected: seerConnected) { return .library(mark) }
        if let count = episodeCount(for: item, enabled: showsEpisodeCount, hidesStatus: hidesStatus) {
            return .episodeCount(count)
        }
        switch indicator {
        case .watched:
            return showsWatchedBadge(for: item, hidesStatus: hidesStatus) ? .watched : nil
        case .unwatched:
            return showsUnwatchedFlag(for: item, hidesStatus: hidesStatus) ? .unwatched : nil
        case .hidden:
            return nil
        }
    }

    package static func episodeCount(
        for item: MediaPlaybackIndicatorState, enabled: Bool, hidesStatus: Bool
    ) -> Int? {
        guard enabled, !hidesStatus, !item.isNotInLibrary,
              item.kind == .series || item.kind == .season,
              let count = item.unwatchedEpisodeCount, count > 0 else { return nil }
        return count
    }

    /// Whether this card should wear a progress bar.
    ///
    /// The snapshot already suppresses positions below the shared display
    /// threshold. An admitted position can still be less than one percent of a
    /// long title, so a separate percentage floor must not hide that progress.
    ///
    /// The upper bound stays: something watched through has no resume point of its
    /// own and reports a full percentage, and it should wear the watched mark
    /// rather than a bar pinned at the end.
    package static func showsProgress(for item: MediaPlaybackIndicatorState) -> Bool {
        guard showsWatchStatus(for: item.kind),
              let percentage = item.playedPercentage,
              percentage < 0.99
        else { return false }
        if let resume = item.resumePosition, resume > 0 { return true }
        // No resume point: a container reporting the fraction of its episodes
        // watched. Keep a floor there, since zero progress is not progress.
        return percentage > 0.01
    }

    package static func hasStartedPlayback(_ item: MediaPlaybackIndicatorState) -> Bool {
        if let percentage = item.playedPercentage, percentage > 0 { return true }
        if let resume = item.resumePosition, resume > 0 { return true }
        return false
    }

    package static func showsWatchedBadge(
        for item: MediaPlaybackIndicatorState,
        hidesStatus: Bool
    ) -> Bool {
        item.isPlayed && !showsProgress(for: item) && !hidesStatus
    }

    package static func showsUnwatchedFlag(
        for item: MediaPlaybackIndicatorState,
        hidesStatus: Bool
    ) -> Bool {
        let hasNoUnwatchedEpisodes = (item.kind == .series || item.kind == .season)
            && item.unwatchedEpisodeCount == 0
        return !item.isPlayed && !hasStartedPlayback(item) && !hidesStatus && !hasNoUnwatchedEpisodes
    }
}
#endif
