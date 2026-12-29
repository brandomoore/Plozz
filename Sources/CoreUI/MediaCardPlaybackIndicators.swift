#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public struct MediaCardPlaybackIndicators: View {
    /// Only the playback and request facts this view actually renders.
    ///
    /// SwiftUI compares a view's stored inputs field-by-field to decide whether
    /// to re-run its body, and `MediaItem` has 56 stored properties including
    /// several arrays. Storing the whole item made every card pay a 56-field
    /// deep comparison — plus a full struct copy — on every update pass. In a
    /// Time Profiler trace of ordinary browsing, `MediaItem.__derived_struct_equals`
    /// and `initializeWithCopy for MediaItem` were among the hottest symbols on
    /// the main thread. Narrowing the input is Apple's prescribed fix.
    private let playback: MediaPlaybackIndicatorState
    private let hidesStatus: Bool
    private let progressBarEnabled: Bool
    private let badgeInset: CGFloat
    private let progressHeight: CGFloat
    private let progressHorizontalInset: CGFloat
    private let progressBottomInset: CGFloat
    private let artworkCornerRadius: CGFloat?
    /// Offline state for this item, drawn bottom-trailing. Lives here (rather than
    /// only inside the resume chip) because "is this downloaded?" is wanted on
    /// EVERY card, including plain browsing posters that carry no chip.
    private let downloadState: MediaDownloadBadgeState?
    private var rendersStatus = true
    private var rendersBottom = true
    private var rendersScrim = true

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzWatchStatusIndicator) private var watchStatusIndicator
    @Environment(\.plozzShowsUnwatchedEpisodeCount) private var showsUnwatchedEpisodeCount
    @Environment(\.plozzShowsProgressBars) private var showsProgressBars
    @Environment(\.plozzEpisodeCountBadgeStyle) private var episodeCountStyle
    /// Whether an unowned title can be requested, or is merely flagged as absent.
    @Environment(\.plozzSeerConnected) private var seerConnected
    /// Published by the hosting card so this chrome can settle back at rest and
    /// come to full strength on focus (tvOS only — see ``PlozzMediaChrome``).
    @Environment(\.plozzChromeIsFocused) private var isFocused
    @Environment(\.nativePosterIndicatorLayer) private var nativeIndicatorLayer

    public init(
        item: MediaItem,
        hidesStatus: Bool = false,
        showsProgressBar: Bool = true,
        badgeInset: CGFloat,
        progressHeight: CGFloat = 0,
        progressHorizontalInset: CGFloat = 0,
        progressBottomInset: CGFloat = 0,
        downloadState: MediaDownloadBadgeState? = nil,
        artworkCornerRadius: CGFloat? = nil
    ) {
        self.init(
            playback: MediaPlaybackIndicatorState(item),
            hidesStatus: hidesStatus, showsProgressBar: showsProgressBar,
            badgeInset: badgeInset, progressHeight: progressHeight,
            progressHorizontalInset: progressHorizontalInset, progressBottomInset: progressBottomInset,
            downloadState: downloadState, artworkCornerRadius: artworkCornerRadius
        )
    }

    init(
        playback: MediaPlaybackIndicatorState,
        hidesStatus: Bool,
        showsProgressBar: Bool,
        badgeInset: CGFloat,
        progressHeight: CGFloat,
        progressHorizontalInset: CGFloat,
        progressBottomInset: CGFloat,
        downloadState: MediaDownloadBadgeState? = nil,
        artworkCornerRadius: CGFloat?
    ) {
        self.playback = playback
        self.hidesStatus = hidesStatus
        self.progressBarEnabled = showsProgressBar
        self.badgeInset = badgeInset
        self.progressHeight = progressHeight
        self.progressHorizontalInset = progressHorizontalInset
        self.progressBottomInset = progressBottomInset
        self.downloadState = downloadState
        self.artworkCornerRadius = artworkCornerRadius
    }

    public var body: some View {
        Color.clear
            // One scrim for ALL bottom chrome, drawn beneath it. Shared with the
            // resume chip (``MediaArtworkChromeScrim``) so a card's bottom edge
            // darkens identically whichever treatment it carries.
            //
            // It used to live inside `progressBar`, which meant a downloaded but
            // unstarted card had its badge floating on bare artwork, and the ramp
            // was a full-length linear fade whose darkening was so spread out it
            // was hard to see at all. The shared scrim holds clear until ~62% and
            // then ramps, so the darkening is concentrated where the chrome is.
            .overlay {
                if nativeIndicatorLayer != .foreground, rendersScrim, let artworkScrim {
                    artworkScrim
                }
            }
            .overlay(alignment: .topTrailing) {
                if rendersStatus { statusIndicator }
            }
            .overlay(alignment: .bottom) {
                if nativeIndicatorLayer != .foreground && rendersBottom && progressBarEnabled {
                    progressBar
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if nativeIndicatorLayer != .foreground && rendersBottom { downloadBadge }
            }
            .allowsHitTesting(false)
    }

    struct BitmapInputs: Equatable, Sendable {
        let playback: MediaPlaybackIndicatorState
        let hidesStatus: Bool
        let progressBarEnabled: Bool
        let badgeInset: CGFloat
        let progressHeight: CGFloat
        let progressHorizontalInset: CGFloat
        let progressBottomInset: CGFloat
        let artworkCornerRadius: CGFloat?
        let downloadState: MediaDownloadBadgeState?
        let rendersStatus: Bool
        let rendersBottom: Bool
        let rendersScrim: Bool
    }

    var bitmapInputs: BitmapInputs {
        BitmapInputs(
            playback: playback, hidesStatus: hidesStatus, progressBarEnabled: progressBarEnabled,
            badgeInset: badgeInset, progressHeight: progressHeight,
            progressHorizontalInset: progressHorizontalInset, progressBottomInset: progressBottomInset,
            artworkCornerRadius: artworkCornerRadius, downloadState: downloadState,
            rendersStatus: rendersStatus, rendersBottom: rendersBottom, rendersScrim: rendersScrim
        )
    }

    fileprivate init(bitmapInputs: BitmapInputs) {
        self.init(
            playback: bitmapInputs.playback, hidesStatus: bitmapInputs.hidesStatus,
            showsProgressBar: bitmapInputs.progressBarEnabled, badgeInset: bitmapInputs.badgeInset,
            progressHeight: bitmapInputs.progressHeight,
            progressHorizontalInset: bitmapInputs.progressHorizontalInset,
            progressBottomInset: bitmapInputs.progressBottomInset,
            downloadState: bitmapInputs.downloadState, artworkCornerRadius: bitmapInputs.artworkCornerRadius
        )
        rendersStatus = bitmapInputs.rendersStatus
        rendersBottom = bitmapInputs.rendersBottom
        rendersScrim = bitmapInputs.rendersScrim
    }

    var statusOnly: Self {
        var result = self
        result.rendersBottom = false
        return result
    }

    var withoutStatus: Self {
        var result = self
        result.rendersStatus = false
        return result
    }

    var withoutScrim: Self {
        var result = self
        result.rendersScrim = false
        return result
    }

    var artworkScrim: MediaArtworkChromeScrim? {
        hasTopChrome || hasBottomChrome
            ? MediaArtworkChromeScrim(top: hasTopChrome, bottom: hasBottomChrome) : nil
    }

    private var showsProgressBar: Bool {
        showsProgressBars && MediaPlaybackIndicatorPresentation.showsProgress(for: playback)
    }

    /// Any chrome along the card's bottom edge that needs the artwork darkened
    /// behind it — the progress bar, the download badge, or both.
    private var hasBottomChrome: Bool {
        hasBottomChrome(showsProgressBars: showsProgressBars)
    }

    // Native artwork is composed before the overlay has a SwiftUI environment.
    func hasBottomChrome(showsProgressBars: Bool) -> Bool {
        rendersBottom && ((progressBarEnabled && showsProgressBars
            && MediaPlaybackIndicatorPresentation.showsProgress(for: playback)) || downloadState != nil)
    }

    /// Only the library mark needs the TOP of the artwork darkened. The watched
    /// badge, unwatched flag, and episode counts have filled shapes that carry their
    /// own contrast; the library mark is a bare glyph and the scrim is the entire
    /// reason it stays legible over pale artwork.
    private var hasTopChrome: Bool {
        guard rendersStatus, case .library = status else { return false }
        return true
    }

    private var status: MediaPlaybackIndicatorPresentation.Status? {
        MediaPlaybackIndicatorPresentation.status(
            for: playback, hidesStatus: hidesStatus, indicator: watchStatusIndicator,
            showsEpisodeCount: showsUnwatchedEpisodeCount, seerConnected: seerConnected
        )
    }

    @ViewBuilder
    private var statusIndicator: some View {
        // A title that isn't in the library takes this slot INSTEAD of watch
        // state, not alongside it. Watch state cannot apply to something you
        // don't have — you have neither watched it nor left it unwatched — so
        // the unwatched flag on an external credit was never information, and
        // the two never compete for the corner.
        switch status {
        case .library(let mark):
            if nativeIndicatorLayer != .background {
                let layout = metrics.posterLibraryMarkLayout(badgeInset: badgeInset)
                MediaLibraryMarkView(mark: mark, size: layout.diameter)
                    .padding(layout.inset)
            }
        case .episodeCount(let count):
            episodeCountBadge(count)
        case .watched:
            if nativeIndicatorLayer != .background {
                MediaWatchedBadge(size: metrics.watchedBadgeSize)
                    .padding(floatingBadgeInset)
            }
        case .unwatched:
            MediaUnwatchedCorner(size: metrics.unwatchedFlagSize)
        case nil:
            EmptyView()
        }
    }

    private func episodeCountBadge(_ count: Int) -> some View {
        MediaEpisodeCountBadge(
            count: count, style: episodeCountStyle, size: metrics.watchedBadgeSize,
            cornerRadius: artworkCornerRadius ?? metrics.posterArtworkCornerRadius
        )
        .padding(episodeCountStyle == .floating ? floatingBadgeInset : 0)
        .accessibilityLabel(Text("Unwatched episodes: \(count)"))
    }

    private var floatingBadgeInset: CGFloat {
        metrics.floatingBadgeInset(minimum: badgeInset)
    }

    /// Offline indicator, pinned to ONE fixed spot in the bottom-trailing corner.
    /// It never moves for the progress bar — a badge that shifts depending on
    /// whether an item happens to be part-watched reads as a glitch across a wall
    /// of cards. The bar yields to it instead (see ``progressTrailingInset``).
    @ViewBuilder
    private var downloadBadge: some View {
        if let downloadState {
            // Same size the resume chip drew it at, so a downloaded card's badge
            // doesn't change scale depending on which chrome path it takes. The
            // larger `watchedBadgeSize` would eat half an 86pt poster.
            MediaDownloadBadge(state: downloadState, size: downloadBadgeSize)
                .padding(.trailing, progressHorizontalInset)
                .padding(.bottom, downloadBadgeBottomInset)
                .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
        }
    }

    private var downloadBadgeSize: CGFloat { metrics.resumeChipAccessorySize }

    /// Centres the badge on the bar's line rather than sharing its baseline — the
    /// badge is taller than the bar, so a shared baseline leaves its mass sitting
    /// above the line. Derived only from constants, so the badge lands in the
    /// identical spot on every card whether or not a bar is drawn.
    private var downloadBadgeBottomInset: CGFloat {
        max(0, progressBottomInset - (downloadBadgeSize - progressHeight) / 2)
    }

    /// The bar runs from the leading edge to just before the download badge, so
    /// the two sit on one line and neither is obscured. With no badge it reaches
    /// the card's normal inset.
    ///
    /// The gap it leaves before the badge is the SAME value as the bar's own edge
    /// inset, so the whole strip is evenly spaced: inset · bar · inset · badge ·
    /// inset.
    private var progressTrailingInset: CGFloat {
        guard downloadState != nil else { return progressHorizontalInset }
        return progressHorizontalInset * 2 + downloadBadgeSize
    }

    @ViewBuilder
    private var progressBar: some View {
        if showsProgressBar, let percentage = playback.playedPercentage {
            let shadowRadius = progressHeight * 0.25
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    // Matches ``ResumeProgressCapsule`` — the same white bar the
                    // resume chip and the detail Play button draw — so progress
                    // reads identically wherever it appears. Deliberately not the
                    // brand blue: colour is reserved for specific moments, and a
                    // white bar sits better over arbitrary artwork.
                    Capsule(style: .continuous)
                        .fill(PlozzMediaChrome.track(isFocused: isFocused))
                    Capsule(style: .continuous)
                        .fill(PlozzMediaChrome.foreground(isFocused: isFocused))
                        .frame(
                            width: max(
                                progressHeight,
                                geometry.size.width * percentage
                            )
                        )
                        .shadow(
                            color: .black.opacity(0.35),
                            radius: shadowRadius
                        )
                }
            }
            .frame(height: progressHeight)
            .padding(.leading, progressHorizontalInset)
            .padding(.trailing, progressTrailingInset)
            .padding(.bottom, progressBottomInset)
        }
    }
}

enum NativePosterIndicators: View, Equatable, Sendable {
    case playback(MediaCardPlaybackIndicators.BitmapInputs)
    case episode(isWatched: Bool, hasProgress: Bool, isVisible: Bool,
                 style: WatchStatusIndicator, badgeSize: CGFloat, flagSize: CGFloat)

    static func media(_ indicators: MediaCardPlaybackIndicators) -> Self {
        .playback(indicators.bitmapInputs)
    }

    func hasContent(indicator: WatchStatusIndicator, showsEpisodeCount: Bool, seerConnected: Bool) -> Bool {
        switch self {
        case .playback(let inputs):
            if inputs.rendersBottom { return true }
            return inputs.rendersStatus && MediaPlaybackIndicatorPresentation.status(
                for: inputs.playback, hidesStatus: inputs.hidesStatus, indicator: indicator,
                showsEpisodeCount: showsEpisodeCount, seerConnected: seerConnected
            ) != nil
        case let .episode(isWatched, hasProgress, isVisible, style, _, _):
            return isVisible && style != .hidden && (style == .watched ? isWatched : !isWatched && !hasProgress)
        }
    }

    @ViewBuilder var body: some View {
        switch self {
        case .playback(let inputs):
            MediaCardPlaybackIndicators(bitmapInputs: inputs)
        case let .episode(isWatched, hasProgress, isVisible, style, badgeSize, flagSize):
            Color.clear.overlay(alignment: .topTrailing) {
                if isVisible {
                    switch style {
                    case .watched:
                        if isWatched {
                            MediaWatchedBadge(size: badgeSize)
                                .padding(max(12, MediaWatchIndicatorStyle.floatingInset(for: badgeSize)))
                        }
                    case .unwatched:
                        if !isWatched && !hasProgress {
                            MediaUnwatchedCorner(size: flagSize)
                        }
                    case .hidden:
                        EmptyView()
                    }
                }
            }
        }
    }
}
#endif
