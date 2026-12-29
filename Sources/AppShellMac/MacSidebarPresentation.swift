#if os(macOS)
import AppKit
import SharedRendering
import SwiftUI

@MainActor
@Observable
final class MacSidebarPresentation {
    static let inset: CGFloat = 3
    private static let hoverWidth: CGFloat = 8
    static let defaultWidth: CGFloat = 205
    private static let duration = 0.2
    private static let movement = "plozz.sidebarDetail"
    @ObservationIgnored weak var anchor: MacPageTransition.Anchor?
    var width = defaultWidth
    private(set) var detailWidth: CGFloat?
    @ObservationIgnored private(set) var transition: CGFloat?

    func layoutDetail(_ width: CGFloat) {
        detailWidth = width
        guard let previous = transition else { return }
        transition = nil
        guard width > 0, previous > 0, let split = anchor?.splitView,
              let page = split.arrangedSubviews.last?.layer else { return }
        let timing = CAMediaTimingFunction(name: .easeInEaseOut)
        // AppKit extends the page behind the sidebar. Keep its far edge stationary
        // while the compositor reveals the already fitted destination.
        let stretch = previous / width
        let delta = page.bounds.width * (1 - page.anchorPoint.x) * (1 - stretch)
        let slide = CABasicAnimation(keyPath: "transform")
        slide.fromValue = CATransform3DScale(CATransform3DMakeTranslation(delta, 0, 0), stretch, 1, 1)
        slide.toValue = CATransform3DIdentity
        slide.duration = Self.duration
        slide.timingFunction = timing
        page.add(slide, forKey: Self.movement)
        if !isPinning, let column = split.arrangedSubviews.first?.layer {
            let motion = CATransition()
            motion.type = columns == .detailOnly ? .reveal : .moveIn
            motion.subtype = columns == .detailOnly ? .fromRight : .fromLeft
            motion.duration = Self.duration
            motion.timingFunction = timing
            column.add(motion, forKey: kCATransition)
        }
    }

    var columns: NavigationSplitViewVisibility = .automatic {
        didSet {
            if columns != .detailOnly { dismissPeek() }
        }
    }
    private(set) var isPeeking = false
    private(set) var isPinning = false
    private(set) var isDocked = false
    fileprivate(set) var peekMounted = false
    @ObservationIgnored private var atEdge = false

    func toggle(reduceMotion: Bool = false) {
        guard !isPinning else { return }
        let split = anchor?.splitView
        if !reduceMotion, let detailWidth, let page = split?.arrangedSubviews.last?.layer {
            let scale = page.animation(forKey: Self.movement) == nil ? 1 : page.presentation()?.transform.m11 ?? 1
            transition = detailWidth * scale
        } else {
            transition = nil
            split?.arrangedSubviews.last?.layer?.removeAnimation(forKey: Self.movement)
            split?.arrangedSubviews.first?.layer?.removeAnimation(forKey: kCATransition)
        }
        if isPeeking && !reduceMotion {
            // Dock the visible panel while the split view makes room underneath it.
            withAnimation(.easeInOut(duration: Self.duration), completionCriteria: .removed) {
                isPinning = true
            } completion: {
                // Keep glass behind the list until the page has moved clear.
                withAnimation(.easeOut(duration: 0.12), completionCriteria: .removed) {
                    self.isDocked = true
                } completion: {
                    self.isPinning = false
                    self.isDocked = false
                }
            }
        }
        // Animating columnVisibility asks every scroll view, hero and grid to
        // lay out again at each divider position. Commit only the final geometry.
        var transaction = Transaction()
        transaction.disablesAnimations = true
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
        let insideEdge = point.x <= Self.hoverWidth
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

struct MacSidebarSplit<Sidebar: View, Detail: View>: View {
    @Bindable var presentation: MacSidebarPresentation
    let navigation: Sidebar
    @ViewBuilder let detail: Detail

    var body: some View {
        NavigationSplitView(columnVisibility: $presentation.columns) {
            navigation
                .ignoresSafeArea(.container, edges: .top)
                .opacity(presentation.isPinning ? 0 : 1)
                .animation(nil, value: presentation.isPinning)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if presentation.columns != .detailOnly, width >= 160 { presentation.width = width }
                }
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(min: 160, ideal: MacSidebarPresentation.defaultWidth, max: 300)
        } detail: { detail }
    }
}

struct MacSidebarDock: View {
    let sidebar: MacSidebarPresentation

    var body: some View {
        MacMusicDock().frame(width: sidebar.detailWidth)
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
    static let height: CGFloat = 52
    static let leadingInset: CGFloat = 14
    let toggle: () -> Void
    @State var hovering = false
    @State private var hoveringToggle = false
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                ForEach([NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton], id: \.rawValue) { kind in
                    MacSidebarWindowButton(kind: kind)
                        .frame(width: 14, height: 14)
                        .overlay {
                            Circle().fill(hovering ? color(kind) : Color.primary.opacity(contrast == .increased ? 0.32 : 0.16))
                                .overlay {
                                    if hovering || differentiate || contrast == .increased {
                                        Image(systemName: symbol(kind))
                                            .font(.system(size: 8, weight: .heavy))
                                            .foregroundStyle(hovering ? Color.black.opacity(0.65) : Color.primary)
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
        }
        .padding(.leading, Self.leadingInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.height)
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

// Keep the standard window actions and accessibility roles without reparenting titlebar views.
struct MacSidebarWindowButton: NSViewRepresentable {
    let kind: NSWindow.ButtonType

    func makeNSView(context: Context) -> NSButton {
        let mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        guard let standard = NSWindow.standardWindowButton(kind, for: mask) else {
            preconditionFailure("Expected a standard titlebar button for \(kind)")
        }
        // Standard window buttons can repaint their colored bezel when the window becomes key.
        let button = NSButton()
        button.isBordered = false
        button.title = ""
        button.setAccessibilityLabel(standard.accessibilityLabel())
        button.setAccessibilitySubrole(standard.accessibilitySubrole())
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

// Reserve titlebar space without covering the sidebar's own window buttons.
struct MacSidebarToolbarInset: NSViewRepresentable {
    let width: CGFloat
    let search: MacSearchField?
    let fieldWidth: CGFloat

    final class SpacerView: NSView {
        var field: NSHostingView<MacSearchField>?
        var fieldWidth: CGFloat = 0
        private var forwardingHit = false

        override func layout() {
            super.layout()
            guard let field, let window else { return }
            // AppKit offsets leading accessories differently for each toolbar style.
            let center = convert(NSPoint(x: window.frame.width / 2, y: 0), from: nil)
            let height: CGFloat = 36
            field.frame = CGRect(x: center.x - fieldWidth / 2, y: (MacSidebarHeader.height - height) / 2,
                                 width: fieldWidth, height: height)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard !forwardingHit, let hit = super.hitTest(point) else { return nil }
            guard hit === self else { return hit }
            guard let content = window?.contentView, let parent = superview else { return nil }
            // AppKit can visit this accessory again while looking for the
            // sidebar controls underneath it. Pass through on that second visit.
            forwardingHit = true
            defer { forwardingHit = false }
            return content.hitTest(parent.convert(point, to: content.superview))
        }
    }

    final class Anchor: NSView {
        let accessory = NSTitlebarAccessoryViewController()
        let spacer = SpacerView()
        var inset: CGFloat = 0

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow {
                accessory.removeFromParent()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            update()
        }

        func update() {
            guard let window, window.styleMask.contains(.titled), inset > 0 else {
                accessory.removeFromParent()
                return
            }
            if !accessory.isViewLoaded {
                accessory.layoutAttribute = .leading
                accessory.view = spacer
            }
            // Reattach to update the toolbar hit region, preserving the active editor.
            let editor = window.firstResponder as? NSTextView
            let field = editor?.delegate as? NSSearchField
            let selection = field?.isDescendant(of: spacer) == true ? editor?.selectedRange() : nil
            if spacer.frame.width != inset { accessory.removeFromParent() }
            spacer.setFrameSize(.init(width: inset, height: MacSidebarHeader.height))
            if !window.titlebarAccessoryViewControllers.contains(accessory) {
                window.addTitlebarAccessoryViewController(accessory)
            }
            if let field, let selection, window.makeFirstResponder(field) {
                field.currentEditor()?.selectedRange = selection
            }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {
        if view.inset != width {
            view.inset = width
            view.update()
        }
        let spacer = view.spacer
        if let search {
            let field = spacer.field ?? NSHostingView(rootView: search)
            if spacer.field == nil {
                field.sizingOptions = []
                field.identifier = .init("browser-search-capsule")
                spacer.addSubview(field)
                spacer.field = field
            }
            field.rootView = search
            spacer.fieldWidth = fieldWidth
            spacer.needsLayout = true
        } else {
            spacer.field?.removeFromSuperview()
            spacer.field = nil
        }
    }
}

struct MacSidebarPeek<Sidebar: View>: ViewModifier {
    let presentation: MacSidebarPresentation
    let sidebar: Sidebar
    let showsSearch: Bool
    @Bindable var search: MacSearchState
    let prompt: LocalizedStringResource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Environment(\.macReduceTransparency) private var opaque
    @Environment(\.themePalette) private var palette
    @State private var revealed = false
    @State private var controlsWidth: CGFloat = 0

    func body(content: Content) -> some View {
        let width = presentation.width + 2 * MacSidebarPresentation.inset
        content
            .overlay(alignment: direction == .leftToRight ? .leading : .trailing) {
                if presentation.peekMounted && (presentation.columns == .detailOnly || presentation.isPinning) {
                    sidebar
                        .frame(width: presentation.width)
                        .background {
                            surface
                                .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
                                .opacity(presentation.isDocked ? 0 : 1)
                        }
                        .padding(presentation.isPinning ? 0 : MacSidebarPresentation.inset)
                        .ignoresSafeArea(.container, edges: .top)
                        .offset(x: revealed ? 0 : -width)
                        .transition(.identity)
                        .allowsHitTesting(presentation.isPeeking)
                        .accessibilityHidden(!presentation.isPeeking)
                        .onAppear { if presentation.isPeeking { reveal(true) } }
                }
            }
            .overlay(alignment: .top) {
                GeometryReader { proxy in
                    let margin = max(228, presentation.width + 12)
                    let fieldWidth = min(325, max(120, proxy.size.width - 2 * margin))
                    let field = MacSearchField(query: $search.query, focusRequest: search.focusRequest,
                                               prompt: prompt, size: .large, focusOnMount: search.query.isEmpty)
                    // The unified toolbar supplies its own leading margin and tracks the pinned divider.
                    let inset = controlsWidth - MacSidebarHeader.leadingInset
                    MacSidebarToolbarInset(width: showsSearch ? (proxy.size.width + fieldWidth) / 2 : inset,
                                           search: showsSearch ? field : nil, fieldWidth: fieldWidth)
                        .allowsHitTesting(false)
                }
                .frame(height: MacSidebarHeader.height)
                .ignoresSafeArea(.container, edges: .top)
            }
            .overlay(alignment: direction == .leftToRight ? .topLeading : .topTrailing) {
                MacSidebarHeader { presentation.toggle(reduceMotion: reduceMotion) }
                    .fixedSize(horizontal: true, vertical: false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { controlsWidth = $0 }
                    .macContentScheme()
                    .ignoresSafeArea(.container, edges: .top)
            }
            .onChange(of: presentation.isPeeking || presentation.isPinning, initial: true) { _, peeking in
                if presentation.columns != .detailOnly {
                    presentation.peekMounted = false
                    revealed = false
                } else if peeking && !presentation.peekMounted { presentation.peekMounted = true }
                else if presentation.peekMounted { reveal(peeking) }
            }
            .onContinuousHover(perform: presentation.hover)
            .onDisappear { presentation.hover(.ended) }
    }

    @ViewBuilder private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .circular)
        if opaque {
            shape.fill(palette.opaqueGradientSurface.fill).overlay { shape.strokeBorder(palette.cardBorder) }
        } else if #available(macOS 26, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape.fill(.regularMaterial)
        }
    }

    private func reveal(_ visible: Bool) {
        // Keep the live list mounted until the slide finishes, including on Escape.
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22), completionCriteria: .removed) {
            revealed = visible
        } completion: {
            if !presentation.isPeeking && !revealed { presentation.peekMounted = false }
        }
    }
}
#endif
