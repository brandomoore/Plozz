import SwiftUI

public struct DetailTopSafeAreaBreakout: ViewModifier {
    public init() {}

    public func body(content: Content) -> some View {
        content.ignoresSafeArea(.container, edges: .top)
    }
}

public struct DetailHeroContentReveal: ViewModifier {
    private let isVisible: Bool
    private let reduceMotion: Bool

    public init(isVisible: Bool, reduceMotion: Bool) {
        self.isVisible = isVisible
        self.reduceMotion = reduceMotion
    }

    public func body(content: Content) -> some View {
        content.mask {
            Rectangle()
                .padding(-600)
                .opacity(reduceMotion || isVisible ? 1 : 0)
                .animation(
                    reduceMotion ? nil : .easeOut(duration: 0.35).delay(0.08),
                    value: isVisible
                )
        }
    }
}
