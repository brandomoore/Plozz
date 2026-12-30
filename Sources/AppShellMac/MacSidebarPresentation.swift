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
    @ObservationIgnored var windowWidth: CGFloat? {
        didSet { finishResize() }
    }
    var width = defaultWidth {
        didSet { if width != oldValue { finishResize() } }
    }
    private(set) var detailWidth: CGFloat?
    private(set) var fittingWidth: CGFloat?
    @ObservationIgnored private var resizeSettlement: Task<Void, Error>?
    @ObservationIgnored private var queuedReduceMotion: Bool?

    func layoutDetail(_ width: CGFloat) {
        detailWidth = width
        if fittingWidth != nil { settleAfterLayout(after: .milliseconds(50)) }
    }

    // AppKit animates the divider independently of the SwiftUI transaction.
    // If the split is constrained or never moves, release the estimate once
    // geometry stops changing instead of waiting forever for an exact match.
    private func settleAfterLayout(after delay: Duration) {
        resizeSettlement?.cancel()
        resizeSettlement = Task { @MainActor [weak self] in
            try await Task.sleep(for: delay)
            try Task.checkCancellation()
            self?.finishResize()
        }
    }

    private func finishResize() {
        resizeSettlement?.cancel()
        resizeSettlement = nil
        fittingWidth = nil
        performQueuedToggle()
    }

    private func performQueuedToggle() {
        guard !isPinning, fittingWidth == nil, let queuedReduceMotion else { return }
        self.queuedReduceMotion = nil
        Task { @MainActor in self.toggle(reduceMotion: queuedReduceMotion) }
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
        // AppKit ignores a second column change before the divider settles.
        if isPinning || fittingWidth != nil {
            queuedReduceMotion = queuedReduceMotion == nil ? reduceMotion : nil
            return
        }
        let target: NavigationSplitViewVisibility = columns == .detailOnly ? .all : .detailOnly
        // AppKit moves both columns together. Fit Home cards once, not at every
        // intermediate divider position, and let any live resize take over.
        if !reduceMotion, let full = windowWidth, let detailWidth, full > width {
            let end = target == .all ? full - width : full
            if abs(detailWidth - end) >= 0.5 {
                fittingWidth = end
                settleAfterLayout(after: .seconds(Self.duration))
            }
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
                    self.performQueuedToggle()
                }
            }
        }
        var transaction = Transaction(animation: reduceMotion ? nil : .snappy(duration: Self.duration))
        transaction.disablesAnimations = reduceMotion
        withTransaction(transaction) { columns = target }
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
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { presentation.windowWidth = $0 }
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
    var back: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Environment(\.macReduceTransparency) private var opaque
    @Environment(\.themePalette) private var palette
    @State private var revealed = false
    @State private var controlsWidth: CGFloat = 0

    func body(content: Content) -> some View {
        let width = presentation.width + 2 * MacSidebarPresentation.inset
        content
            .overlay(alignment: direction == .leftToRight ? .topLeading : .topTrailing) {
                if presentation.columns == .detailOnly, let back {
                    // AppKit's toolbar is above the floating sidebar. Put collapsed Back in the page layer.
                    Button("Back", systemImage: "chevron.backward", action: back)
                        .labelStyle(.iconOnly)
                        .modifier(MacHeroButton(.icon))
                        .keyboardShortcut("[", modifiers: .command)
                        .help("Back")
                        .accessibilityIdentifier("browser-back")
                        .allowsHitTesting(!presentation.peekMounted)
                        .accessibilityHidden(presentation.peekMounted)
                        .macContentScheme()
                        .padding(direction == .leftToRight ? .leading : .trailing, controlsWidth + MacHeroButton.spacing)
                        .frame(height: MacSidebarHeader.height)
                        .ignoresSafeArea(.container, edges: .top)
                }
            }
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
            guard visible == revealed, visible == presentation.isPeeking else { return }
            if !visible { presentation.peekMounted = false }
        }
    }
}
#endif
