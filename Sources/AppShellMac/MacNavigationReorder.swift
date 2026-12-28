#if os(macOS)
import AppKit
import SharedRendering
import SwiftUI

/// Keep the profile order unchanged until release. Measure slots before moving
/// the gap so a row sliding under the pointer can't trigger another crossing.
@MainActor @Observable
class MacRowReorder<Key: Hashable> {
    @MainActor @Observable
    final class Lift {
        let key: Key
        let frame: CGRect
        let order: [Key]
        let source: Int
        var slots: [CGRect]
        private var travel: ClosedRange<CGFloat> {
            let origin = slots[source]
            return (slots[0].minY - origin.minY)...(slots[slots.count - 1].maxY - origin.maxY)
        }
        var offset: CGFloat = 0
        var scrolled: CGFloat = 0
        var target: Int
        var settling = false

        var distance: CGFloat {
            let origin = slots[source]
            let slot = slots[target]
            return target > source ? slot.maxY - origin.maxY : slot.minY - origin.minY
        }

        // A live rail moves with its scroll document and the insertion gap.
        // Subtract both movements instead of mounting a second copy of the rail.
        var inlineOffset: CGFloat { offset + scrolled - distance }

        init(order: [Key], source: Int, frame: CGRect, slots: [CGRect]) {
            self.order = order
            self.source = source
            self.key = order[source]
            self.frame = frame
            self.slots = slots
            target = source
        }

        func clamp(_ delta: CGFloat) -> CGFloat {
            min(travel.upperBound, max(travel.lowerBound, delta))
        }

        func destination(for delta: CGFloat) -> Int {
            let origin = slots[source]
            var next = target
            // A small dead band prevents repeated ticks at the same midpoint.
            while next + 1 < order.count {
                let index = next < source ? next : next + 1
                let edge = index < source ? origin.minY : origin.maxY
                guard slots[index].height > 0, edge + delta > slots[index].midY + 2 else { break }
                next += 1
            }
            while next > 0 {
                let index = next > source ? next : next - 1
                let edge = index < source ? origin.minY : origin.maxY
                guard slots[index].height > 0, edge + delta < slots[index].midY - 2 else { break }
                next -= 1
            }
            return next
        }
    }

    private(set) var lift: Lift?
    @ObservationIgnored var frames: [Key: CGRect] = [:]
    @ObservationIgnored private var escape: Any?
    let lazy: Bool

    init(lazy: Bool = false) {
        self.lazy = lazy
    }

    func displayed<Item>(_ items: [Item], id: KeyPath<Item, Key>) -> [Item] {
        guard let lift, lift.source != lift.target,
              items.prefix(lift.order.count).map({ $0[keyPath: id] }) == lift.order else { return items }
        var result = items
        result.insert(result.remove(at: lift.source), at: lift.target)
        return result
    }

    func begin(key: Key, order: [Key], frame: CGRect, slots: [CGRect], grip: NSView) {
        guard lift == nil, let index = order.firstIndex(of: key),
              slots.count == order.count, slots[0].minY <= slots[index].minY,
              slots[index].maxY <= slots[slots.count - 1].maxY else { return }
        lift = Lift(order: order, source: index, frame: frame, slots: slots)
        escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window = grip.window] event in
            guard event.window === window, event.keyCode == 53 else { return event }
            self?.cancel()
            return nil
        }
    }

    func drag(delta: CGFloat, scrolled: CGFloat, reduceMotion: Bool) {
        guard let lift, !lift.settling else { return }
        let travel = lift.clamp(delta + scrolled)
        lift.scrolled = scrolled
        lift.offset = travel - scrolled
        let next = lift.destination(for: travel)
        guard next != lift.target else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            // A quick crossing can precede the stack's first observation of this lift.
            withMutation(keyPath: \.lift) { lift.target = next }
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    func end(scrolled: CGFloat, reduceMotion: Bool, commit: @escaping (Key) -> Void) {
        guard let lift, !lift.settling else { return }
        lift.settling = true
        lift.scrolled = scrolled
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) {
            lift.offset = lift.distance - scrolled
        } completion: {
            guard self.lift === lift else { return }
            self.cancel()
            if lift.source != lift.target { commit(lift.order[lift.target]) }
        }
    }

    func cancel() {
        if let escape { NSEvent.removeMonitor(escape); self.escape = nil }
        lift = nil
    }
}

@MainActor
final class MacNavigationReorder: MacRowReorder<String> {
    var sidebarFrames: [MacBrowser.Destination: CGRect] = [:]

    func begin(key: String, plan: MacNavigationPlan, grip: NSView, destination: MacBrowser.Destination) {
        // Include offscreen rows and move a multi-source section as a unit.
        let order = plan.sections.enabled
        guard let index = order.firstIndex(of: key), let rowFrame = sidebarFrames[destination],
              let table = grip.enclosingScrollView?.documentView as? NSTableView,
              plan.visible.reduce(0, { $0 + $1.tableRowCount }) == table.numberOfRows else { return }
        var start = 0
        let slots = plan.visible.prefix(order.count).map { item in
            let count = item.tableRowCount
            defer { start += count }
            return table.rect(ofRow: start).union(table.rect(ofRow: start + count - 1))
        }
        let row = table.row(at: grip.convert(CGPoint(x: grip.bounds.midX, y: grip.bounds.midY), to: table))
        guard row >= 0, slots.indices.contains(index) else { return }
        let cell = table.rect(ofRow: row)
        let frame = CGRect(x: rowFrame.minX, y: rowFrame.minY + slots[index].minY - cell.minY,
                           width: rowFrame.width, height: slots[index].height - cell.height + rowFrame.height)
        begin(key: key, order: order, frame: frame, slots: slots, grip: grip)
    }
}

/// Take the primary press before NSTableView starts selecting or dragging.
/// Only the sidebar treats a plain click as a selection.
struct MacReorderGrip<Key: Hashable>: NSViewRepresentable {
    let reorder: MacRowReorder<Key>
    let key: Key
    var select: (() -> Void)?
    var actions: MacReorderActions?
    let begin: (NSView) -> Void
    let commit: (Key) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> Grip {
        let grip = Grip()
        grip.focusRingType = .exterior
        return grip
    }

    func updateNSView(_ view: Grip, context: Context) {
        view.input = self
        view.reduceMotion = reduceMotion
        guard let actions else { return }
        let locale = context.environment.locale
        view.setAccessibilityElement(actions.canStep)
        view.setAccessibilityRole(.handle)
        view.setAccessibilityLabel(actions.name)
        let help: LocalizedStringResource = actions.canStep ? "Drag to reorder, or press Option-Up or Option-Down." : "Drag to reorder"
        view.toolTip = help.macString(locale: locale)
        view.setAccessibilityHelp(view.toolTip)
        view.setAccessibilityCustomActions(view.moveActions(locale: locale))
        let position = LocalizedStringResource("\(actions.position) of \(actions.count)").macString(locale: locale)
        let previous = view.accessibilityValue() as? String
        view.setAccessibilityValue(position)
        if previous != nil, previous != position, view.isAccessibilityFocused() {
            NSAccessibility.post(element: view, notification: .valueChanged)
        }
    }

    final class Grip: NSView {
        var input: MacReorderGrip?
        var reduceMotion = false
        private var start: CGFloat?
        private var initialScroll: CGFloat = 0
        private var dragging = false
        private var scrollY: CGFloat { enclosingScrollView?.contentView.bounds.minY ?? 0 }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var acceptsFirstResponder: Bool { input?.actions?.canStep == true }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() { bounds.fill() }

        override func resetCursorRects() {
            if input?.actions != nil { addCursorRect(bounds, cursor: .openHand) }
        }

        func moveActions(locale: Locale) -> [NSAccessibilityCustomAction] {
            func action(
                _ title: LocalizedStringResource, _ direction: KeyPath<MacReorderActions, MacReorderActions.Move?>
            ) -> NSAccessibilityCustomAction? {
                guard input?.actions?[keyPath: direction] != nil else { return nil }
                return NSAccessibilityCustomAction(name: title.macString(locale: locale)) { [weak self] in
                    guard let self, window != nil, let input, input.reorder.lift == nil,
                          let move = input.actions?[keyPath: direction] else { return false }
                    move(self)
                    return true
                }
            }
            return [action("Move Up", \.up), action("Move Down", \.down)].compactMap { $0 }
        }

        override func keyDown(with event: NSEvent) {
            let modifiers = event.modifierFlags.intersection([.option, .command, .control, .shift])
            guard let actions = input?.actions, modifiers == .option,
                  event.keyCode == 125 || event.keyCode == 126 else { return super.keyDown(with: event) }
            if event.keyCode == 126 { actions.up?(self) } else { actions.down?(self) }
        }

        override func mouseDown(with event: NSEvent) {
            guard input?.reorder.lift == nil else { return }
            start = event.locationInWindow.y
            initialScroll = scrollY
            dragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let input, let start else { return }
            let delta = start - event.locationInWindow.y
            if !dragging {
                guard abs(delta) >= 4 else { return }
                dragging = true
                input.begin(self)
            }
            guard input.reorder.lift != nil else { return }
            autoscroll(with: event)
            input.reorder.drag(delta: delta, scrolled: scrollY - initialScroll, reduceMotion: reduceMotion)
        }

        override func mouseUp(with event: NSEvent) {
            guard let input, start != nil else { return }
            start = nil
            if dragging {
                input.reorder.end(scrolled: scrollY - initialScroll, reduceMotion: reduceMotion, commit: input.commit)
            } else if bounds.contains(convert(event.locationInWindow, from: nil)), let select = input.select {
                if let table = enclosingScrollView?.documentView as? NSTableView { window?.makeFirstResponder(table) }
                select()
            }
        }
    }
}

struct MacRowLift<Key: Hashable, Label: View>: ViewModifier {
    let reorder: MacRowReorder<Key>
    @ViewBuilder let label: (Key) -> Label
    @Environment(\.themePalette) private var palette
    @Environment(\.controlActiveState) private var active

    func body(content: Content) -> some View {
        content
            .overlay {
                if let lift = reorder.lift {
                    GeometryReader { proxy in
                        let bounds = proxy.frame(in: .global)
                        let shape = RoundedRectangle(cornerRadius: 9)
                        label(lift.key)
                            .frame(width: lift.frame.width, height: lift.frame.height, alignment: .leading)
                            .background {
                                shape.fill(palette.opaqueGradientSurface.fill)
                                    .overlay { shape.fill(palette.primaryText.opacity(0.15)) }
                                    .overlay { shape.strokeBorder(palette.cardBorder) }
                                    .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
                                    .padding(.horizontal, -6)
                            }
                            .position(x: lift.frame.midX - bounds.minX,
                                      y: lift.frame.midY - bounds.minY + lift.offset)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .onChange(of: active) { if active == .inactive { reorder.cancel() } }
            .onDisappear { reorder.cancel() }
    }
}

struct MacReorderActions {
    typealias Move = (NSView?) -> Void

    let name: String
    let position: Int
    let count: Int
    var up: Move?
    var down: Move?
    var canStep: Bool { up != nil || down != nil }

    @ViewBuilder var buttons: some View {
        if let up { Button("Move Up") { up(nil) } }
        if let down { Button("Move Down") { down(nil) } }
    }
}

struct MacRowHandle<Key: Hashable>: View {
    let reorder: MacRowReorder<Key>
    let key: Key
    let order: [Key]
    let actions: MacReorderActions
    var lifted = false
    let move: (IndexSet, Int) -> Void

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .contentShape(.rect)
            .accessibilityHidden(true)
            .overlay {
                if !lifted {
                    MacReorderGrip(reorder: reorder, key: key, actions: actions) { grip in
                        guard let frame = reorder.frames[key] else { return }
                        let slots = reorder.lazy ? reorder.lazySlots(order) : order.compactMap { reorder.frames[$0] }
                        reorder.begin(key: key, order: order, frame: frame, slots: slots, grip: grip)
                    } commit: { target in
                        guard let index = order.firstIndex(of: key), let to = order.firstIndex(of: target) else { return }
                        move(IndexSet(integer: index), to > index ? to + 1 : to)
                    }
                }
            }
    }
}

extension MacRowReorder {
    // The lazy Home stack measures new neighbors as autoscroll reveals them.
    // Only their heights matter; their current origins already include the gap.
    fileprivate func lazySlots(_ order: [Key]) -> [CGRect] {
        var y: CGFloat = 0
        return order.map {
            var frame = frames[$0] ?? .zero
            frame.origin.y = y
            y += frame.height
            return frame
        }
    }

    func measureLazyRow(_ key: Key, frame: CGRect) {
        let previous = frames.updateValue(frame, forKey: key)
        guard let lift, !lift.settling, previous?.height != frame.height else { return }
        lift.slots = lazySlots(lift.order)
    }
}

/// The same live gap as the sidebar, with a separate grip so switches and
/// editors keep their native clicks. The move uses SwiftUI's onMove offsets.
struct MacReorderRows<Key: Hashable, Row: View>: View {
    let order: [Key]
    var inSheet = false
    var settingID: ((Key) -> String)?
    let label: (Key, Locale) -> String?
    let move: (IndexSet, Int) -> Void
    @ViewBuilder let content: (Key) -> Row
    @State private var reorder = MacRowReorder<Key>()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale

    var body: some View {
        let handles = reorder.handles(order: order, locale: locale, reduceMotion: reduceMotion, label: label, move: move)
        VStack(spacing: inSheet ? 16 : 0) {
            ForEach(reorder.displayed(order, id: \.self), id: \.self) { key in
                row(key, actions: handles[key])
                    .padding(.vertical, inSheet ? 0 : 7)
                    .opacity(reorder.lift?.key == key ? 0 : 1)
                    .onGeometryChange(for: CGRect.self) {
                        // Sheets put the space between rows instead of inside them.
                        $0.frame(in: .global).insetBy(dx: 0, dy: inSheet ? -7 : 0)
                    } action: {
                        reorder.frames[key] = $0
                    }
                    .overlay(alignment: .bottom) {
                        if !inSheet && key != order.last && reorder.lift == nil { Divider() }
                    }
            }
        }
        .modifier(MacRowLift(reorder: reorder) { key in
            if order.contains(key) { row(key, actions: handles[key], lifted: true) }
        })
        .onChange(of: order) { reorder.cancel() }
    }

    @ViewBuilder
    private func row(_ key: Key, actions: MacReorderActions?, lifted: Bool = false) -> some View {
        let row = HStack(spacing: 10) {
            if let actions {
                MacRowHandle(reorder: reorder, key: key, order: order, actions: actions, lifted: lifted, move: move)
            }
            content(key)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .contextMenu { actions?.buttons }
        if let settingID, !lifted {
            row.macSetting(settingID(key))
        } else {
            row
        }
    }
}

extension MacRowReorder {
    func handles(order: [Key], locale: Locale, reduceMotion: Bool, label: (Key, Locale) -> String?,
                 move: @escaping (IndexSet, Int) -> Void) -> [Key: MacReorderActions] {
        let reorder = self
        guard order.count > 1 else { return [:] }
        // Only an explicit drag or toggle may cross Disabled. A step must not turn a provider off.
        let rows = order.indices.compactMap { index in label(order[index], locale).map { (index, $0) } }
        var handles: [Key: MacReorderActions] = [:]
        for (position, (index, name)) in rows.enumerated() {
            func step(_ delta: Int) -> MacReorderActions.Move? {
                let neighbor = position + delta
                guard rows.indices.contains(neighbor), rows[neighbor].0 == index + delta else { return nil }
                return { grip in
                    guard reorder.lift == nil else { return }
                    if reorder.lazy, let grip, let scroll = grip.enclosingScrollView, let document = scroll.documentView {
                        // Key repeat can beat AppKit layout. Scroll from the grip's latest position
                        // before the lazy stack can retire it.
                        grip.window?.contentView?.layoutSubtreeIfNeeded()
                        let height = reorder.frames[order[index + delta]]?.height ?? scroll.contentSize.height / 2
                        let target = grip.convert(grip.bounds, to: document).offsetBy(dx: 0, dy: CGFloat(delta) * height)
                        document.scrollToVisible(target.insetBy(dx: 0, dy: -MacPageLayout.headerHeight - MacPageLayout.verticalInset))
                    }
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                        move(IndexSet(integer: index), delta < 0 ? index - 1 : index + 2)
                    } completion: { [weak grip] in
                        guard let grip, grip.window?.firstResponder === grip || grip.isAccessibilityFocused(),
                              reorder.lift == nil else { return }
                        grip.scrollToVisible(grip.bounds.insetBy(dx: 0, dy: -7))
                    }
                }
            }
            handles[order[index]] = MacReorderActions(name: name, position: position + 1, count: rows.count,
                                                      up: step(-1), down: step(1))
        }
        return handles
    }
}
#endif
