import SwiftUI
#if os(iOS)
import UIKit
#endif

public struct PlozzReservedPlaceholder<Placeholder: View, Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let isPending: Bool
    private let revealsPlaceholder: Bool
    private let placeholder: Placeholder
    private let content: Content

    public init(
        isPending: Bool,
        revealsPlaceholder: Bool = false,
        @ViewBuilder placeholder: () -> Placeholder,
        @ViewBuilder content: () -> Content
    ) {
        self.isPending = isPending
        self.revealsPlaceholder = revealsPlaceholder
        self.placeholder = placeholder()
        self.content = content()
    }

    public var body: some View {
        Group {
            if isPending {
                placeholder
                    .opacity(revealsPlaceholder ? 1 : 0)
                    .accessibilityHidden(!revealsPlaceholder)
                    .transition(.opacity)
            } else {
                content
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: isPending)
    }
}

public struct PlozzFadeInOnAppear: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    #if os(iOS)
    @State private var pageHasAppeared = false
    #endif
    private let duration: Double
    private let isReady: Bool
    private let hasRevealed: Binding<Bool>?

    public init(duration: Double = 0.24, isReady: Bool = true, hasRevealed: Binding<Bool>? = nil) {
        self.duration = duration
        self.isReady = isReady
        self.hasRevealed = hasRevealed
        _visible = State(initialValue: hasRevealed?.wrappedValue ?? false)
    }

    private var canReveal: Bool {
        #if os(iOS)
        isReady && pageHasAppeared
        #else
        isReady
        #endif
    }

    public func body(content: Content) -> some View {
        content
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
            #if os(iOS)
            .plozzOnPageAppearanceChange { pageHasAppeared = $0 }
            #endif
            .task(id: canReveal) {
                guard canReveal, !visible, !Task.isCancelled else { return }
                if reduceMotion {
                    reveal()
                } else {
                    withAnimation(.easeOut(duration: duration)) { reveal() }
                }
            }
            .onChange(of: hasRevealed?.wrappedValue) { _, revealed in
                if revealed == true, !visible { visible = true }
            }
    }

    private func reveal() {
        visible = true
        hasRevealed?.wrappedValue = true
    }
}

#if os(iOS)
private struct PlozzPageAppearanceReader: UIViewControllerRepresentable {
    let startsDuringTransition: Bool
    let onChange: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.startsDuringTransition = startsDuringTransition
        controller.onChange = onChange
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.startsDuringTransition = startsDuringTransition
        controller.onChange = onChange
    }

    final class Controller: UIViewController {
        var startsDuringTransition = false
        var onChange: ((Bool) -> Void)?

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onChange?(true)
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            onChange?(startsDuringTransition)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            onChange?(false)
        }
    }
}
#endif

public extension View {
    #if os(iOS)
    func plozzOnPageAppearanceChange(
        startsDuringTransition: Bool = false,
        perform: @escaping (Bool) -> Void
    ) -> some View {
        background {
            PlozzPageAppearanceReader(startsDuringTransition: startsDuringTransition, onChange: perform)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
    #endif

    func plozzFadeInOnAppear(
        duration: Double = 0.24, isReady: Bool = true, hasRevealed: Binding<Bool>? = nil
    ) -> some View {
        modifier(PlozzFadeInOnAppear(duration: duration, isReady: isReady, hasRevealed: hasRevealed))
    }
}
