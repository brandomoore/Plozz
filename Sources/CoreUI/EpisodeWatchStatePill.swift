#if canImport(SwiftUI)
import SwiftUI
import CoreModels

/// The shared resume/runtime chip overlay drawn on a landscape thumbnail — used
/// identically by episode cards and immediate-play (Continue Watching / landscape
/// library) cards so both read the same. A soft bottom-leading legibility scrim
/// with the white play/progress/time chip (in progress) or plain runtime (not
/// started), no solid capsule. Renders nothing when the item has no runtime to
/// show. Callers gate it on artwork being visible (not blurred/hidden).
public struct ResumeChipOverlay: View {
    private let item: MediaItem
    private let downloadState: MediaDownloadBadgeState?
    private let showsMenu: Bool
    private let detailText: String?
    private let showsPlayGlyphWhenIdle: Bool
    private let bottomScrimStart: CGFloat?
    private let bottomScrimDepth: CGFloat?
    private let compactHorizontalLayout: Bool
    private var rendersScrim = true
    private var scrimOutset: CGFloat = 0
    private var playbackTextSize: CGFloat?
    private var playbackInset: CGFloat?

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var textSize: CGFloat { playbackTextSize ?? metrics.resumeChipFontSize }
    private var contentInset: CGFloat { playbackInset ?? metrics.resumeChipInset }

    func fittingPlaybackText(size: CGFloat?, inset: CGFloat?) -> Self {
        var result = self
        result.playbackTextSize = size
        result.playbackInset = inset
        return result
    }

    func extendingScrim(by outset: CGFloat) -> Self {
        var result = self
        result.scrimOutset = outset
        return result
    }

    /// - Parameters:
    ///   - downloadState: optional trailing download affordance. `nil` renders the
    ///     chip as before, so surfaces with no download concept are unaffected.
    ///   - showsMenu: draws the visible "…" actions menu. A press-and-hold menu is
    ///     discoverable on tvOS (cards focus before they're chosen) but hidden on a
    ///     touch card, so touch surfaces opt in.
    ///   - detailText: a short qualifier shown before the duration (e.g. `S4 E1`).
    ///   - showsPlayGlyphWhenIdle: give the not-started form a play glyph and no
    ///     progress bar.
    ///   - bottomScrimStart: where the legibility scrim starts darkening, as a
    ///     fraction of the artwork's height. `nil` keeps the shared default.
    ///   - bottomScrimDepth: how dark that scrim gets at the bottom edge. `nil`
    ///     keeps the shared default; a host that lays its own wash over the same
    ///     region passes less, since the two compound.
    public init(
        item: MediaItem,
        downloadState: MediaDownloadBadgeState? = nil,
        showsMenu: Bool = false,
        detailText: String? = nil,
        showsPlayGlyphWhenIdle: Bool = false,
        bottomScrimStart: CGFloat? = nil,
        bottomScrimDepth: CGFloat? = nil,
        compactHorizontalLayout: Bool = false
    ) {
        self.item = item
        self.downloadState = downloadState
        self.showsMenu = showsMenu
        self.detailText = detailText
        self.showsPlayGlyphWhenIdle = showsPlayGlyphWhenIdle
        self.bottomScrimStart = bottomScrimStart
        self.bottomScrimDepth = bottomScrimDepth
        self.compactHorizontalLayout = compactHorizontalLayout
    }

    public var body: some View {
        // The scrim exists for the chrome's legibility, so with nothing to show
        // there's nothing to darken — a card with no runtime stays clean.
        if hasBottomChrome || showsMenu {
            Color.clear
                .overlay {
                    if rendersScrim, let artworkScrim { artworkScrim }
                }
                .overlay(alignment: .topLeading) {
                    if showsMenu {
                        MediaItemEllipsisMenu(item: item)
                    }
                }
            .allowsHitTesting(showsMenu)
            .overlay(alignment: .bottom) {
                // The bar is sized against the CARD, not a constant. At its full
                // width it fits a landscape thumbnail comfortably, but a poster in
                // a dense grid can be ~86pt wide, where a fixed bar plus the time
                // text would overflow the card. Reading the host's width keeps the
                // wide cards pixel-identical and only shrinks where it must.
                //
                // On a card whose bar is flexible (see `flexesToFitRow`) this is a
                // CEILING rather than the width: the label outranks the bar, so
                // what it actually gets is whatever the label leaves, up to this.
                // The ceiling itself stays the tuned width — a share of the card
                // was tried instead and gave a gauge that ran most of the way
                // across a wide tvOS card.
                GeometryReader { geometry in
                    let spacingInset = compactHorizontalLayout
                        ? min(contentInset, geometry.size.width * 0.05) : contentInset
                    let barWidth = min(
                        metrics.resumeChipBarWidth,
                        max(20, geometry.size.width * 0.42)
                    )
                    let stacksDownload = prioritizesText && dynamicTypeSize.isAccessibilitySize && downloadState != nil
                    let layout = stacksDownload
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacingInset * 0.5))
                        : AnyLayout(HStackLayout(alignment: .center, spacing: spacingInset * 0.5))
                    layout {
                        if item.cardRuntimeText != nil
                            || item.resumeProgressFraction != nil
                            || (showsPlayGlyphWhenIdle && detailText?.isEmpty == false) {
                            EpisodeWatchStatePill(
                                item: item,
                                showsRuntimeWhenIdle: true,
                                showsWatched: false,
                                showsBackground: false,
                                barWidth: barWidth,
                                barHeight: metrics.resumeChipBarHeight,
                                detailText: detailText,
                                showsPlayGlyphWhenIdle: showsPlayGlyphWhenIdle,
                                spacing: compactHorizontalLayout ? spacingInset * 0.5 : 8
                            )
                            .fittingText(
                                size: prioritizesText || prioritizesProgress ? textSize : nil,
                                singleLine: playbackTextSize != nil,
                                minimumBarWidth: prioritizesProgress ? min(barWidth, max(24, 4 * metrics.resumeChipBarHeight)) : nil
                            )
                            .font(.system(size: textSize, weight: .semibold))
                            // The card grows with Dynamic Type to keep this label
                            // whole (see `PlozzMetrics.continueWatchingWidth`),
                            // but that growth is capped so a card can't outgrow a
                            // phone. Past the cap this is what keeps "S1, E1 ·
                            // 43m" readable instead of "S1, E1 · 4…": a smaller
                            // label still says which episode, a truncated one
                            // does not.
                            .minimumScaleFactor(0.6)
                        }
                        // Keeps the download badge pinned trailing whether or not
                        // the pill is present, so it never drifts to the leading edge.
                        if !stacksDownload {
                            Spacer(minLength: spacingInset * 0.5)
                        }
                        if let downloadState {
                            MediaDownloadBadge(
                                state: downloadState,
                                size: metrics.resumeChipAccessorySize
                            )
                            .frame(maxWidth: stacksDownload ? .infinity : nil, alignment: .trailing)
                        }
                    }
                    .background {
                        if prioritizesText {
                            GeometryReader { contentGeometry in
                                Color.clear.preference(
                                    key: PortraitPlaybackHeightKey.self,
                                    value: ceil(contentGeometry.size.height) + contentInset + 4
                                )
                            }
                        }
                    }
                    .padding(contentInset)
                    .frame(
                        width: geometry.size.width,
                        height: geometry.size.height,
                        alignment: .bottom
                    )
                }
                .allowsHitTesting(false)
            }
        }
    }

    var withoutScrim: Self {
        var result = self
        result.rendersScrim = false
        return result
    }

    private var prioritizesText: Bool {
        if playbackTextSize != nil { return true }
        #if os(iOS)
        return compactHorizontalLayout
        #else
        return false
        #endif
    }

    private var prioritizesProgress: Bool {
        #if os(iOS)
        return !compactHorizontalLayout && playbackTextSize == nil
        #else
        return false
        #endif
    }

    var artworkScrim: MediaArtworkChromeScrim? {
        guard hasBottomChrome || showsMenu else { return nil }
        return MediaArtworkChromeScrim(
            top: showsMenu, bottom: hasBottomChrome,
            bottomStart: bottomScrimStart ?? 0.52,
            bottomDepth: bottomScrimDepth ?? 0.78
        )
        .extendingEdges(by: scrimOutset)
    }

    /// Anything to draw along the bottom edge. Resume progress counts even with no
    /// runtime text — see `EpisodeWatchStatePill.State.inProgress`.
    private var hasBottomChrome: Bool {
        item.cardRuntimeText != nil
            || item.resumeProgressFraction != nil
            || downloadState != nil
            // A designation alone is worth a chip: on a series-artwork card it is
            // the only thing naming the episode.
            || (showsPlayGlyphWhenIdle && detailText?.isEmpty == false)
    }

}
#endif
