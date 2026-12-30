#if canImport(SwiftUI)
import SwiftUI
import CoreModels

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
                            .minimumScaleFactor(0.6)
                        }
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

    private var hasBottomChrome: Bool {
        item.cardRuntimeText != nil
            || item.resumeProgressFraction != nil
            || downloadState != nil
            || (showsPlayGlyphWhenIdle && detailText?.isEmpty == false)
    }

}
#endif
