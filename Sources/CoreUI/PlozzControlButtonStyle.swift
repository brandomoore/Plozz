#if canImport(SwiftUI)
import SwiftUI

public enum PlozzControlShape: Equatable {
    case capsule
    case circle
}

public extension View {
    func plozzGlassPillButton(isSelected: Bool = false, shape: PlozzControlShape = .capsule) -> some View {
        modifier(PlozzGlassPillButtonModifier(isSelected: isSelected, shape: shape))
    }
}

struct PlozzGlassPillButtonModifier: ViewModifier {
    var isSelected: Bool
    var shape: PlozzControlShape
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .buttonStyle(PlozzOpaquePillButtonStyle(isSelected: isSelected, shape: shape))
                .focusEffectDisabled()
        } else if #available(iOS 26.0, tvOS 26.0, *) {
            if isSelected {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.glass)
            }
        } else {
            content
                .buttonStyle(PlozzOpaquePillButtonStyle(isSelected: isSelected, shape: shape))
                .focusEffectDisabled()
        }
    }
}

/// Switching between glass button styles on selection changes tab identity and can send tvOS focus
/// back to the first season.
public struct PlozzSeasonTabStyle: ButtonStyle {
    var isSelected: Bool
    var horizontalPadding: CGFloat

    public init(isSelected: Bool) {
        self.init(isSelected: isSelected, horizontalPadding: PlozzContentTabsLayout.horizontalPadding)
    }

    public init(isSelected: Bool, horizontalPadding: CGFloat) {
        self.isSelected = isSelected
        self.horizontalPadding = horizontalPadding
    }

    public func makeBody(configuration: Configuration) -> some View {
        TabBody(configuration: configuration, isSelected: isSelected, horizontalPadding: horizontalPadding)
    }

    static func mountsBasePill(isSelected: Bool) -> Bool { isSelected }

    private struct TabBody: View {
        let configuration: ButtonStyle.Configuration
        let isSelected: Bool
        let horizontalPadding: CGFloat
        @Environment(\.isFocused) private var isFocused
        @Environment(\.plozzReduceTransparency) private var reduceTransparency
        @Environment(\.plozzReducePanelGlass) private var reducePanelGlass
        @Environment(\.themePalette) private var palette

        private var active: Bool { isFocused || isSelected }

        private var foreground: Color {
            if isFocused { return .black }
            if isSelected { return palette.primaryText }
            return palette.secondaryText
        }

        var body: some View {
            configuration.label
                .font(.subheadline.weight(active ? .semibold : .regular))
                .foregroundStyle(foreground)
                .transaction { $0.animation = nil }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, PlozzContentTabsLayout.verticalPadding)
                .background(pill)
                .scaleEffect(configuration.isPressed ? 0.96 : (isFocused ? 1.06 : 1.0))
                .animation(.easeOut(duration: 0.16), value: isFocused)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }

        private var pill: some View {
            let shape = Capsule(style: .continuous)
            return ZStack {
                if PlozzSeasonTabStyle.mountsBasePill(isSelected: isSelected) {
                    basePill(shape).opacity(isSelected && !isFocused ? 1 : 0)
                }
                focusPill(shape).opacity(isFocused ? 1 : 0)
            }
            .transaction { $0.animation = nil }
        }

        private func focusPill(_ shape: Capsule) -> some View {
            shape.fill(.white)
        }

        @ViewBuilder
        private func basePill(_ shape: Capsule) -> some View {
            if reduceTransparency {
                shape.fill(palette.cardSurface)
            } else if reducePanelGlass {
                shape
                    .fill(.clear)
                    .plozzFrostedBackground(shape)
                    .plozzFrostedBorder(shape)
            } else if #available(iOS 26.0, tvOS 26.0, *) {
                shape.fill(.clear).glassEffect(.regular, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
        }
    }
}

public struct PlozzOpaquePillButtonStyle: ButtonStyle {
    var isSelected: Bool
    var shape: PlozzControlShape

    public init(isSelected: Bool = false, shape: PlozzControlShape = .capsule) {
        self.isSelected = isSelected
        self.shape = shape
    }

    public func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, isSelected: isSelected, shape: shape)
    }

    private struct PillBody: View {
        let configuration: ButtonStyle.Configuration
        let isSelected: Bool
        let shape: PlozzControlShape
        @Environment(\.isFocused) private var isFocused
        @Environment(\.themePalette) private var palette

        private var fill: Color {
            if isFocused { return .white }
            if isSelected { return palette.accent }
            return palette.cardSurface
        }
        private var foreground: Color {
            if isFocused { return .black }
            if isSelected { return palette.onAccent }
            return palette.primaryText
        }
        private var border: Color {
            (isFocused || isSelected) ? .clear : palette.cardBorder
        }

        var body: some View {
            Group {
                switch shape {
                case .capsule:
                    styled(Capsule(style: .continuous))
                case .circle:
                    styled(Circle())
                }
            }
            .scaleEffect(configuration.isPressed ? 0.96 : (isFocused ? 1.06 : 1.0))
            .shadow(
                color: .black.opacity(isFocused ? 0.28 : 0.0),
                radius: isFocused ? 12 : 0, x: 0, y: isFocused ? 6 : 0
            )
            .animation(.easeOut(duration: 0.16), value: isFocused)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }

        @ViewBuilder
        private func styled<S: InsettableShape>(_ s: S) -> some View {
            let isCircle = (shape == .circle)
            configuration.label
                .foregroundStyle(foreground)
                .padding(.horizontal, isCircle ? 12 : 22)
                .padding(.vertical, isCircle ? 12 : 14)
                .background(fill, in: s)
                .overlay(s.strokeBorder(border, lineWidth: 1))
                .clipShape(s)
        }
    }
}

#endif
