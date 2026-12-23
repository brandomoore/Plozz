#if canImport(SwiftUI)
import SwiftUI
import SharedRendering

/// The segments of a page's mode switch. Each is its own focus target, unlike a native segmented picker on tvOS.
public struct SegmentedPillStyle: ButtonStyle {
    private let isSelected: Bool

    public init(isSelected: Bool) { self.isSelected = isSelected }

    public func makeBody(configuration: Configuration) -> some View {
        SegmentBody(configuration: configuration, isSelected: isSelected)
    }

    private struct SegmentBody: View {
        let configuration: ButtonStyle.Configuration
        let isSelected: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.themePalette) private var palette

        var body: some View {
            configuration.label
                .font(.body)
                .foregroundStyle(isFocused
                    ? (colorScheme == .dark ? Color.black : .white)
                    : (isSelected ? palette.primaryText : palette.secondaryText))
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background {
                    Capsule()
                        .fill(isFocused
                            ? (colorScheme == .dark ? Color.white : .black)
                            : palette.primaryText.opacity(isSelected ? 0.18 : 0))
                }
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.16), value: isFocused)
                .animation(.easeOut(duration: 0.16), value: isSelected)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

public extension View {
    /// The capsule behind a row of `SegmentedPillStyle` buttons.
    func segmentedPillTrack() -> some View { modifier(SegmentedPillTrack()) }
}

private struct SegmentedPillTrack: ViewModifier {
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
            .padding(6)
            .background {
                if reduceTransparency {
                    Capsule().fill(palette.raised.fill)
                } else {
                    Capsule().fill(.regularMaterial)
                }
            }
    }
}
#endif
