import SwiftUI

public extension View {
    func loadingMoreOnScroll(
        _ loadMore: (@MainActor () async -> Void)?,
        trailingPlaceholderWidth: CGFloat = 0
    ) -> some View {
        modifier(MediaRowPagination(loadMore: loadMore, trailingPlaceholderWidth: trailingPlaceholderWidth))
    }
}

private struct MediaRowPagination: ViewModifier {
    let loadMore: (@MainActor () async -> Void)?
    let trailingPlaceholderWidth: CGFloat
    @State private var isVisible = false
    @State private var boundary: CGFloat?

    func body(content: Content) -> some View {
        if let loadMore {
            content
                .onScrollGeometryChange(for: CGFloat?.self) { geometry in
                    let loadedWidth = (geometry.contentSize.width - trailingPlaceholderWidth).rounded()
                    guard geometry.containerSize.width > 0, loadedWidth > 0,
                          loadedWidth - geometry.visibleRect.maxX
                            <= geometry.containerSize.width / 2 else { return nil }
                    return loadedWidth
                } action: { _, boundary in
                    self.boundary = boundary
                }
                .onScrollVisibilityChange(threshold: 0.1) { isVisible = $0 }
                // Key requests to laid-out content width, excluding skeletons. A
                // page number can advance before layout, and skeletons can restart
                // the request that creates them.
                .task(id: isVisible ? boundary : nil) {
                    if isVisible, boundary != nil { await loadMore() }
                }
        } else {
            content
        }
    }
}
