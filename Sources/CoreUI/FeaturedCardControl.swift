#if canImport(UIKit)
import CoreModels
import SwiftUI

public struct FeaturedCardControl<Video: View>: View {
    private let item: MediaItem
    private let size: CGSize
    private let spoilers: SpoilerSettings
    private let subtitle: LocalizedStringResource?
    private let release: UpcomingRelease?
    private let onFocus: (Bool) -> Void
    private let onSelect: () -> Void
    private let video: Video
    @PlozzCardFocus private var focused: Bool
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    #if os(iOS)
    private var onArtworkSelect: ((MediaArtworkZoomSource) -> Void)?

    public func artworkNavigation(_ action: @escaping (MediaArtworkZoomSource) -> Void) -> Self {
        var copy = self
        copy.onArtworkSelect = action
        return copy
    }
    #endif

    public init(
        item: MediaItem, size: CGSize, spoilers: SpoilerSettings, subtitle: LocalizedStringResource? = nil, release: UpcomingRelease? = nil,
        onFocus: @escaping (Bool) -> Void = { _ in }, onSelect: @escaping () -> Void,
        @ViewBuilder video: () -> Video
    ) {
        self.item = item
        self.size = size
        self.spoilers = spoilers
        self.subtitle = subtitle
        self.release = release
        self.onFocus = onFocus
        self.onSelect = onSelect
        self.video = video()
    }

    private var artwork: FeaturedCardArtwork<Video> {
        FeaturedCardArtwork(item: item, size: size, spoilerSettings: spoilers, subtitle: subtitle, release: release) { video }
    }

    public var body: some View {
        #if os(tvOS)
        televisionControl
            .mediaItemContextMenu(for: item)
            .onChange(of: focused) { _, value in onFocus(value) }
        #else
        MediaArtworkZoomButton(id: item.stablePresentationID) { source in
            if let onArtworkSelect { onArtworkSelect(source) }
            else { onSelect() }
        } label: {
            artwork
                .contentShape(RoundedRectangle(cornerRadius: metrics.borderlessLandscapeCornerRadius, style: .continuous))
                .mediaArtworkZoomSource(cornerRadius: metrics.borderlessLandscapeCornerRadius)
                .mediaItemContextMenu(for: item)
        }
        .buttonStyle(.plain)
        #endif
    }

    #if os(tvOS)
    @ViewBuilder private var televisionControl: some View {
        if focusStyle.usesSystemEffect {
            artwork.nativeButton(focus: $focused, action: onSelect)
        } else {
            artwork
                .plozzFocusHalo(cornerRadius: metrics.borderlessLandscapeCornerRadius, focusScale: 1.04, isFocused: focused)
                .focusableCard(isFocused: $focused, cornerRadius: metrics.borderlessLandscapeCornerRadius, action: onSelect)
                .accessibilityLabel(spoilers.shouldHideText(for: item) ? Text(spoilers.maskedTitle(for: item)) : Text(verbatim: item.title))
                .accessibilityValue(subtitle.map { Text($0) } ?? Text(verbatim: ""), isEnabled: subtitle != nil)
                .plozzCardFocusTransition(isFocused: focused)
        }
    }
    #endif
}
#endif
