#if canImport(SwiftUI)
import CoreModels
import SwiftUI

/// A scan can promote a folder to a show or movie in place. Changing its footprint then can move
/// tvOS focus.
public struct MediaFolderCardLabel: View {
    private let item: MediaItem
    private let reservesSubtitleSpace: Bool
    private let action: () -> Void

    public init(
        item: MediaItem,
        reservesSubtitleSpace: Bool = true,
        action: @escaping () -> Void = {}
    ) {
        self.item = item
        self.reservesSubtitleSpace = reservesSubtitleSpace
        self.action = action
    }

    public var body: some View {
        PosterCardView(
            item: item,
            style: .poster,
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
