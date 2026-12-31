#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public struct MediaFolderCardLabel: View {
    private let item: MediaItem
    private let style: PosterCardView.Style
    private let reservesSubtitleSpace: Bool
    private let action: () -> Void

    public init(
        item: MediaItem,
        style: PosterCardView.Style = .poster,
        reservesSubtitleSpace: Bool = true,
        action: @escaping () -> Void = {}
    ) {
        self.item = item
        self.style = style
        self.reservesSubtitleSpace = reservesSubtitleSpace
        self.action = action
    }

    public var body: some View {
        PosterCardView(
            item: item,
            style: style,
            enablesAsyncArtworkFallback: false,
            reservesSubtitleSpace: reservesSubtitleSpace,
            action: action
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(item.title))
        .accessibilityValue(Text("Folder"))
        .accessibilityHint(Text("Open folder"))
    }
}
#endif
