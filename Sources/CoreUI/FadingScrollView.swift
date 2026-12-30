#if canImport(SwiftUI)
import SwiftUI

public struct FadingScrollView<Content: View>: View {
    private let maxHeight: CGFloat
    private let fadeLength: CGFloat
    private let verticalContentInset: CGFloat
    private let fadesTop: Bool
    private let content: Content
    private let space = "FadingScrollView"

    @State private var contentHeight: CGFloat = 0
    @State private var viewportHeight: CGFloat = 0
    @State private var scrolled: CGFloat = 0

    public init(
        maxHeight: CGFloat = 620,
        fadeLength: CGFloat = 34,
        verticalContentInset: CGFloat = 8,
        fadesTop: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.maxHeight = maxHeight
        self.fadeLength = fadeLength
        self.verticalContentInset = verticalContentInset
        self.fadesTop = fadesTop
        self.content = content()
    }

    private var overflowing: Bool { contentHeight > viewportHeight + 1 }
    private var showTopFade: Bool { fadesTop && overflowing && scrolled > 2 }
    private var showBottomFade: Bool {
        overflowing && (scrolled + viewportHeight) < (contentHeight - 2)
    }
    private var resolvedHeight: CGFloat {
        contentHeight <= 0 ? maxHeight : min(contentHeight, maxHeight)
    }

    public var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            content
                .padding(.vertical, verticalContentInset)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: ScrollMetricsKey.self,
                            value: ScrollMetrics(
                                offset: -proxy.frame(in: .named(space)).minY,
                                height: proxy.size.height
                            )
                        )
                    }
                )
        }
        .scrollClipDisabled()
        .coordinateSpace(name: space)
        .frame(height: resolvedHeight)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: ViewportHeightKey.self, value: proxy.size.height)
            }
        )
        .onPreferenceChange(ScrollMetricsKey.self) { metrics in
            scrolled = max(0, metrics.offset)
            contentHeight = metrics.height
        }
        .onPreferenceChange(ViewportHeightKey.self) { viewportHeight = $0 }
        .mask(fadeMask)
    }

    private var fadeMask: some View {
        GeometryReader { proxy in
            let height = max(proxy.size.height, 1)
            let fraction = min(max(fadeLength / height, 0), 0.45)
            LinearGradient(
                stops: maskStops(fraction: fraction),
                startPoint: .top,
                endPoint: .bottom
            )
            .padding(.horizontal, -400)
        }
    }

    private func maskStops(fraction: CGFloat) -> [Gradient.Stop] {
        var stops: [Gradient.Stop] = []
        stops.append(.init(color: showTopFade ? .clear : .black, location: 0))
        if showTopFade { stops.append(.init(color: .black, location: fraction)) }
        if showBottomFade { stops.append(.init(color: .black, location: 1 - fraction)) }
        stops.append(.init(color: showBottomFade ? .clear : .black, location: 1))
        return stops
    }
}

private struct ScrollMetrics: Equatable {
    var offset: CGFloat
    var height: CGFloat
}

private struct ScrollMetricsKey: PreferenceKey {
    static var defaultValue = ScrollMetrics(offset: 0, height: 0)
    static func reduce(value: inout ScrollMetrics, nextValue: () -> ScrollMetrics) {
        let next = nextValue()
        if next.height > 0 { value = next }
    }
}

private struct ViewportHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
#endif
