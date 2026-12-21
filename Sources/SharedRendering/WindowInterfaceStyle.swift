#if os(iOS) || os(macOS)
import SwiftUI
#if os(iOS)
import UIKit

private struct WindowInterfaceStyleApplier: UIViewRepresentable {
    let style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> StyleApplierView {
        StyleApplierView(style: style)
    }

    func updateUIView(_ uiView: StyleApplierView, context: Context) {
        uiView.apply(style)
    }

    final class StyleApplierView: UIView {
        private var style: UIUserInterfaceStyle

        init(style: UIUserInterfaceStyle) {
            self.style = style
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func apply(_ style: UIUserInterfaceStyle) {
            self.style = style
            if window?.overrideUserInterfaceStyle != style {
                window?.overrideUserInterfaceStyle = style
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.overrideUserInterfaceStyle = style
        }
    }
}

#else
import AppKit

private struct WindowInterfaceStyleApplier: NSViewRepresentable {
    let style: NSAppearance.Name?

    func makeNSView(context: Context) -> StyleApplierView { StyleApplierView() }

    func updateNSView(_ view: StyleApplierView, context: Context) {
        view.style = style
    }

    final class StyleApplierView: NSView {
        var style: NSAppearance.Name? {
            didSet { apply() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        private func apply() {
            guard let window, window.appearance?.name != style else { return }
            window.appearance = style.flatMap(NSAppearance.init(named:))
        }
    }
}
#endif

public extension View {
    /// Pass the selected theme's preference, never the resolved device scheme.
    func syncsWindowInterfaceStyle(_ colorScheme: ColorScheme?) -> some View {
        #if os(iOS)
        background(WindowInterfaceStyleApplier(style: colorScheme.map {
            $0 == .light ? .light : .dark
        } ?? .unspecified))
        #else
        background(WindowInterfaceStyleApplier(style: colorScheme.map {
            $0 == .light ? .aqua : .darkAqua
        }))
        #endif
    }
}
#endif
