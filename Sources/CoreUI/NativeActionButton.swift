#if canImport(SwiftUI)
import SwiftUI
#if os(iOS)
import UIKit
#endif

public enum ActionButtonProminence {
    case primary
    case secondary
}

public extension View {
    /// Regular secondary actions, independent of the surrounding row or header typography.
    func plozzInlineActionButton(iconOnly: Bool = false) -> some View {
        labelStyle(InlineActionLabelStyle(iconOnly: iconOnly))
            .plozzActionButton(role: .secondary)
            .buttonBorderShape(iconOnly ? .circle : .capsule)
            .controlSize(.regular)
            .font(.body)
            .settingsControlTarget()
    }

    func plozzActionButton(role: ActionButtonProminence = .primary) -> some View {
        modifier(NativeActionButtonModifier(prominence: role))
    }

    @ViewBuilder
    func plozzPageActionButton(role: ActionButtonProminence = .primary) -> some View {
        #if os(iOS)
        modifier(NativeActionButtonModifier(prominence: role, usesPageActionAppearance: true))
            .controlSize(.large)
        #else
        plozzActionButton(role: role)
        #endif
    }

    /// Full-width mobile page actions share label metrics; toolbars keep native sizing.
    @ViewBuilder
    func plozzPageActionLabel() -> some View {
        #if os(iOS)
        self
            .font(.body)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 32)
        #else
        self
        #endif
    }
}

private struct InlineActionLabelStyle: LabelStyle {
    let iconOnly: Bool
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var spacing = PlozzTheme.Spacing.xSmall
    @ScaledMetric(relativeTo: .body) private var endInset = PlozzTheme.Spacing.small
    // Two ems inside the native regular border gives both shapes the same face height.
    @ScaledMetric(relativeTo: .body) private var labelSide = 2 * UIFont.labelFontSize
    #else
    @ScaledMetric(relativeTo: .body) private var spacing = PlozzTheme.Spacing.xxSmall
    #endif

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        label(configuration)
            .frame(minWidth: iconOnly ? labelSide : nil, minHeight: labelSide)
        #else
        label(configuration)
        #endif
    }

    @ViewBuilder
    private func label(_ configuration: Configuration) -> some View {
        if iconOnly {
            Label(configuration)
                .labelStyle(.iconOnly)
        } else {
            HStack(spacing: spacing) {
                configuration.icon.accessibilityHidden(true)
                configuration.title
            }
            #if os(iOS)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, endInset)
            #endif
        }
    }
}

private struct NativeActionButtonModifier: ViewModifier {
    let prominence: ActionButtonProminence
    var usesPageActionAppearance = false
    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    @ViewBuilder
    func body(content: Content) -> some View {
        switch prominence {
        case .primary:
            primary(content)
        case .secondary:
            if #available(iOS 26.0, tvOS 26.0, *) {
                content.buttonStyle(.glass)
            } else {
                content.buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder
    private func primary(_ content: Content) -> some View {
        #if os(iOS)
        // Native prominent buttons assume white ink even when the theme's tint is white.
        let button = content.tint(palette.accent)
            .foregroundStyle(isEnabled ? palette.onAccent : palette.secondaryText)
        #else
        let button = content
        #endif
        if #available(iOS 26.0, tvOS 26.0, *) {
            if usesPageActionAppearance && !isEnabled {
                button.buttonStyle(.glass)
            } else {
                button.buttonStyle(.glassProminent)
            }
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }
}
#endif
