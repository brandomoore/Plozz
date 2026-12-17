import SwiftUI
#if os(iOS)
import UIKit

@MainActor
public final class MediaRequestAnchor {
    public fileprivate(set) weak var view: UIView?

    public init() {}

    public func setSource(_ view: UIView?) {
        self.view = view
    }
}

public extension EnvironmentValues {
    @Entry var mediaRequestAnchor: MediaRequestAnchor?
}

private struct RequestSourceView: UIViewRepresentable {
    let source: MediaRequestAnchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        source.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif

/// Only the pressed control anchors the choices, even when multiple rows share submission state.
public struct MediaRequestButton<Label: View>: View {
    #if os(iOS)
    @Environment(\.mediaRequestAnchor) private var anchor
    @State private var source = MediaRequestAnchor()
    #endif
    private let isSubmitting: Bool
    private let action: () -> Void
    private let label: (Bool) -> Label

    public init(isSubmitting: Bool, action: @escaping () -> Void, @ViewBuilder label: @escaping (Bool) -> Label) {
        self.isSubmitting = isSubmitting
        self.action = action
        self.label = label
    }

    private var showsProgress: Bool {
        #if os(iOS)
        isSubmitting && (anchor == nil || (source.view != nil && anchor?.view === source.view))
        #else
        isSubmitting
        #endif
    }

    public var body: some View {
        Button {
            #if os(iOS)
            anchor?.setSource(source.view)
            #endif
            action()
        } label: {
            label(showsProgress)
        }
        .disabled(isSubmitting)
        .accessibilityValue(Text("Loading"), isEnabled: showsProgress)
        #if os(iOS)
        .background { RequestSourceView(source: source) }
        #endif
    }
}
