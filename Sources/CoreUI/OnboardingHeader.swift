#if canImport(SwiftUI)
import SwiftUI

public enum OnboardingNavigationDirection: Sendable {
    case forward
    case backward
}

public enum OnboardingPageMotion {
    public static func transition(
        direction: OnboardingNavigationDirection,
        reduceMotion: Bool
    ) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let enteringEdge: Edge = direction == .forward ? .trailing : .leading
        let leavingEdge: Edge = direction == .forward ? .leading : .trailing
        return .asymmetric(
            insertion: .move(edge: enteringEdge)
                .combined(with: .scale(scale: 0.96)),
            removal: .move(edge: leavingEdge)
                .combined(with: .scale(scale: 0.98))
        )
    }

    public static func animation(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeInOut(duration: 0.14)
            : .smooth(duration: 0.55, extraBounce: 0)
    }
}

public struct OnboardingHeader: View {
    private let title: Text
    private let subtitle: Text?

    public init(_ title: Text, subtitle: Text? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    public var body: some View {
        VStack(spacing: PlozzTheme.Spacing.xSmall) {
            title
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)

            if let subtitle {
                subtitle
                    .font(.subheadline)
                    .plozzForeground(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 720)
            }
        }
    }
}

#if os(tvOS)
public struct ProfileSetupControls: ViewModifier {
    private let back: (() -> Void)?
    private let close: (() -> Void)?
    @State private var enteredContent = false

    public init(back: (() -> Void)?, close: (() -> Void)?) {
        self.back = back
        self.close = close
    }

    public func body(content: Content) -> some View {
        VStack(spacing: 0) {
            HStack {
                if let back {
                    Button(action: back) { Label("Back", systemImage: "chevron.backward") }
                }
                Spacer()
                if let close { Button("Close", action: close) }
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            .focusSection()
            .disabled(!enteredContent)
            .onExitCommand(perform: back)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .focusSection()
                .background {
                    NativeFocusRegionObserver(isEnabled: !enteredContent) { enteredContent = true }
                }
        }
    }
}
#endif
#endif
