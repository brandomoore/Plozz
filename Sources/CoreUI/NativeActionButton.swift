#if canImport(SwiftUI)
import SwiftUI
#if os(tvOS)
import CoreModels
#endif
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
            .buttonBorderShape(iconOnly ? .circle : .capsule)
            .plozzActionButton(role: .secondary)
            .controlSize(.regular)
            .font(.body)
            .settingsControlTarget()
    }

    func plozzActionButton(role: ActionButtonProminence = .primary) -> some View {
        modifier(NativeActionButtonModifier(prominence: role))
    }

    @ViewBuilder
    func plozzPageActionButton(role: ActionButtonProminence = .primary, size: ControlSize = .large) -> some View {
        #if os(iOS)
        modifier(NativeActionButtonModifier(prominence: role, usesPageActionAppearance: true))
            .controlSize(size)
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
            .modifier(MobileActionLabelFrame(layout: .page))
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct MobileActionLabelFrame: ViewModifier {
    enum Layout { case icon, inline, page }

    let layout: Layout
    @Environment(\.controlSize) private var controlSize
    // Two body ems inside the native regular border matches circles and capsules.
    @ScaledMetric(relativeTo: .body) private var regularSide = 2 * UIFont.labelFontSize

    func body(content: Content) -> some View {
        content.frame(minWidth: layout == .icon ? regularSide : nil,
                      maxWidth: layout == .page ? .infinity : nil,
                      minHeight: layout == .page && controlSize != .regular ? 32 : regularSide)
    }
}
#endif

private struct InlineActionLabelStyle: LabelStyle {
    let iconOnly: Bool
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var spacing = PlozzTheme.Spacing.xSmall
    @ScaledMetric(relativeTo: .body) private var endInset = PlozzTheme.Spacing.small
    #else
    @ScaledMetric(relativeTo: .body) private var spacing = PlozzTheme.Spacing.xxSmall
    #endif

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        label(configuration)
            .modifier(MobileActionLabelFrame(layout: iconOnly ? .icon : .inline))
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
    #if os(tvOS)
    private static let needsExplicitCapsule: Bool = {
        if #available(tvOS 27, *) { return false }
        if #available(tvOS 26, *) { return HardwarePerformanceTier.resolve(override: nil).isLegacy }
        return false
    }()
    #endif
    let prominence: ActionButtonProminence
    var usesPageActionAppearance = false
    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(tvOS)
        if Self.needsExplicitCapsule {
            styled(content).buttonBorderShape(.capsule)
        } else {
            styled(content)
        }
        #else
        styled(content)
        #endif
    }

    @ViewBuilder
    private func styled(_ content: Content) -> some View {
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
