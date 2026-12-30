import SwiftUI

public struct HeroActionRow<Content: View>: View {
    private let stacksVertically: Bool
    private let alignment: HorizontalAlignment
    private let spacing: CGFloat
    private let content: Content

    public init(
        stacksVertically: Bool = false,
        alignment: HorizontalAlignment = .center,
        spacing: CGFloat = 12,
        @ViewBuilder content: () -> Content
    ) {
        self.stacksVertically = stacksVertically
        self.alignment = alignment
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        let layout = stacksVertically
            ? AnyLayout(VStackLayout(alignment: alignment, spacing: spacing))
            : AnyLayout(HStackLayout(spacing: spacing))
        layout { content }
            .fixedSize(horizontal: !stacksVertically, vertical: true)
    }
}
