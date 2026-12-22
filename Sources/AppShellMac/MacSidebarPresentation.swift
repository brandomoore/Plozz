#if os(macOS)
import AppKit
import SharedRendering
import SwiftUI

@MainActor
@Observable
final class MacSidebarPresentation {
    static let inset: CGFloat = 8
    static let defaultWidth: CGFloat = 205
    var width = defaultWidth

    var columns: NavigationSplitViewVisibility = .automatic {
        didSet {
            if columns != .detailOnly { dismissPeek() }
        }
    }
    private(set) var isPeeking = false
    @ObservationIgnored private var atEdge = false

    func toggle(reduceMotion: Bool = false) {
        // A visible peek is already at the destination. Swap columns without replaying the entrance.
        var transaction = Transaction(animation: .snappy(duration: 0.22))
        if isPeeking || reduceMotion {
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        withTransaction(transaction) {
            columns = columns == .detailOnly ? .all : .detailOnly
        }
    }

    func hover(_ phase: HoverPhase) {
        guard case .active(let point) = phase else {
            atEdge = false
            dismissPeek()
            return
        }
        let insideEdge = point.x <= Self.inset
        if columns == .detailOnly, insideEdge, !atEdge {
            isPeeking = true
        } else if point.x > width + Self.inset {
            dismissPeek()
        }
        // Escape at the edge must not reopen the panel on the next vertical move.
        atEdge = insideEdge
    }

    func dismissPeek() {
        if isPeeking { isPeeking = false }
    }
}

// Keep native keyboard selection, but let the row paint its own highlight on glass.
struct MacSidebarSelectionStyle: NSViewRepresentable {
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {}

    final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var ancestor = superview
            while let view = ancestor {
                if let table = view as? NSTableView {
                    table.selectionHighlightStyle = .none
                    break
                }
                ancestor = view.superview
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct MacSidebarHeader: View {
    let toggle: () -> Void
    @State var hovering = false
    @State private var hoveringToggle = false
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                ForEach([NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton], id: \.rawValue) { kind in
                    let tinted = hovering || differentiate || contrast == .increased
                    MacSidebarWindowButton(kind: kind)
                        .frame(width: 14, height: 14)
                        .overlay {
                            Circle().fill(tinted ? color(kind) : Color.primary.opacity(0.16))
                                .overlay {
                                    if tinted {
                                        Image(systemName: symbol(kind))
                                            .font(.system(size: 8, weight: .heavy))
                                            .foregroundStyle(.black.opacity(0.65))
                                    }
                                }
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                }
            }
            .padding(5)
            .contentShape(.rect)
            .onHover { hovering = $0 }
            Button(action: toggle) {
                Label("Toggle Sidebar", systemImage: "sidebar.left")
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .padding(6)
                    .contentShape(.rect)
                    .background(.primary.opacity(hoveringToggle ? 0.1 : 0), in: .rect(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .onHover { hoveringToggle = $0 }
            .help("Toggle Sidebar")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
    }

    private func color(_ kind: NSWindow.ButtonType) -> Color {
        switch kind {
        case .closeButton: .red
        case .miniaturizeButton: .yellow
        default: .green
        }
    }

    private func symbol(_ kind: NSWindow.ButtonType) -> String {
        switch kind {
        case .closeButton: "xmark"
        case .miniaturizeButton: "minus"
        default: "arrow.up.right.and.arrow.down.left"
        }
    }
}

// Use AppKit's standard buttons, without reparenting the window's titlebar views.
struct MacSidebarWindowButton: NSViewRepresentable {
    let kind: NSWindow.ButtonType

    func makeNSView(context: Context) -> NSButton {
        let mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        guard let button = NSWindow.standardWindowButton(kind, for: mask) else {
            preconditionFailure("Expected a standard titlebar button for \(kind)")
        }
        button.isTransparent = true
        button.target = context.coordinator
        button.action = #selector(Coordinator.perform(_:))
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(kind) }

    @MainActor final class Coordinator {
        let kind: NSWindow.ButtonType
        init(_ kind: NSWindow.ButtonType) { self.kind = kind }

        @objc func perform(_ sender: NSButton) {
            guard let window = sender.window else { return }
            switch kind {
            case .closeButton: window.performClose(sender)
            case .miniaturizeButton: window.performMiniaturize(sender)
            case .zoomButton:
                if NSEvent.modifierFlags.contains(.option) { window.performZoom(sender) }
                else { window.toggleFullScreen(sender) }
            default: break
            }
        }
    }
}

struct MacSidebarPeek<Sidebar: View>: ViewModifier {
    let presentation: MacSidebarPresentation
    let sidebar: Sidebar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Environment(\.macReduceTransparency) private var opaque
    @Environment(\.themePalette) private var palette
    @State private var mounted = false
    @State private var revealed = false

    func body(content: Content) -> some View {
        let width = presentation.width + 2 * MacSidebarPresentation.inset
        content
            .overlay(alignment: direction == .leftToRight ? .leading : .trailing) {
                if mounted && presentation.columns == .detailOnly {
                    sidebar
                        .frame(width: presentation.width)
                        .background { surface }
                        .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
                        .padding(MacSidebarPresentation.inset)
                        .ignoresSafeArea(.container, edges: .top)
                        .offset(x: revealed ? 0 : -width)
                        .allowsHitTesting(presentation.isPeeking)
                        .accessibilityHidden(!presentation.isPeeking)
                        .onAppear { if presentation.isPeeking { reveal(true) } }
                }
            }
            .onChange(of: presentation.isPeeking, initial: true) { _, peeking in
                if presentation.columns != .detailOnly {
                    mounted = false
                    revealed = false
                } else if peeking && !mounted { mounted = true }
                else if mounted { reveal(peeking) }
            }
            .onContinuousHover(perform: presentation.hover)
            .onDisappear { presentation.hover(.ended) }
    }

    @ViewBuilder private var surface: some View {
        if #available(macOS 26, *) {
            let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true)
            if opaque {
                shape.fill(palette.opaqueGradientSurface.fill).overlay { shape.stroke(palette.cardBorder) }
            } else {
                Color.clear.glassEffect(.regular, in: shape)
            }
        } else if opaque {
            RoundedRectangle(cornerRadius: 8).fill(palette.opaqueGradientSurface.fill)
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(palette.cardBorder) }
        } else {
            RoundedRectangle(cornerRadius: 8).fill(.regularMaterial)
        }
    }

    private func reveal(_ visible: Bool) {
        // Keep the live list mounted until the slide finishes, including on Escape.
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22), completionCriteria: .removed) {
            revealed = visible
        } completion: {
            if !presentation.isPeeking && !revealed { mounted = false }
        }
    }
}
#endif
