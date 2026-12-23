#if os(macOS)
import AppKit
import SharedRendering
import SwiftUI

/// Keep the profile order unchanged until release. Measure slots before moving
/// the gap so a row sliding under the pointer can't trigger another crossing.
@MainActor @Observable
final class MacNavigationReorder {
    typealias Shortcut = MacNavigationPlan.Shortcut

    @MainActor @Observable
    final class Lift {
        let key: String
        let frame: CGRect
        let order: [String]
        let source: Int
        let slots: [CGRect]
        let travel: ClosedRange<CGFloat>
        var offset: CGFloat = 0
        var target: Int
        var settling = false

        init(order: [String], source: Int, frame: CGRect, slots: [CGRect]) {
            self.order = order
            self.source = source
            self.key = order[source]
            self.frame = frame
            self.slots = slots
            let origin = slots[source]
            travel = (slots[0].minY - origin.minY)...(slots[slots.count - 1].maxY - origin.maxY)
            target = source
        }

        func destination(for delta: CGFloat) -> Int {
            let origin = slots[source]
            var next = target
            // A small dead band prevents repeated ticks at the same midpoint.
            while next + 1 < order.count {
                let index = next < source ? next : next + 1
                let edge = index < source ? origin.minY : origin.maxY
                guard edge + delta > slots[index].midY + 2 else { break }
                next += 1
            }
            while next > 0 {
                let index = next > source ? next : next - 1
                let edge = index < source ? origin.minY : origin.maxY
                guard edge + delta < slots[index].midY - 2 else { break }
                next -= 1
            }
            return next
        }
    }

    private(set) var lift: Lift?
    @ObservationIgnored var settingsFrames: [String: CGRect] = [:]
    @ObservationIgnored var sidebarFrames: [MacBrowser.Destination: CGRect] = [:]
    @ObservationIgnored private var escape: Any?

    func displayed(_ items: [Shortcut]) -> [Shortcut] {
        guard let lift, lift.source != lift.target,
              items.prefix(lift.order.count).map(\.id) == lift.order else { return items }
        var result = items
        result.insert(result.remove(at: lift.source), at: lift.target)
        return result
    }

    func begin(key: String, plan: MacNavigationPlan, grip: NSView, destination: MacBrowser.Destination?) {
        let order = plan.sections.enabled
        guard lift == nil, let index = order.firstIndex(of: key) else { return }
        let frame: CGRect
        let slots: [CGRect]
        if let destination {
            // Include offscreen rows and move a multi-source section as a unit.
            guard let rowFrame = sidebarFrames[destination],
                  let table = grip.enclosingScrollView?.documentView as? NSTableView,
                  plan.visible.reduce(0, { $0 + $1.tableRowCount }) == table.numberOfRows else { return }
            var start = 0
            slots = plan.visible.prefix(order.count).map { item in
                let count = item.tableRowCount
                defer { start += count }
                return table.rect(ofRow: start).union(table.rect(ofRow: start + count - 1))
            }
            let row = table.row(at: grip.convert(CGPoint(x: grip.bounds.midX, y: grip.bounds.midY), to: table))
            guard row >= 0, slots.indices.contains(index) else { return }
            let cell = table.rect(ofRow: row)
            frame = CGRect(x: rowFrame.minX, y: rowFrame.minY + slots[index].minY - cell.minY,
                           width: rowFrame.width, height: slots[index].height - cell.height + rowFrame.height)
        } else {
            guard let row = settingsFrames[key] else { return }
            frame = row
            slots = order.compactMap { settingsFrames[$0] }
        }
        guard slots.count == order.count, slots[0].minY <= slots[index].minY,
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
        let travel = min(lift.travel.upperBound, max(lift.travel.lowerBound, delta + scrolled))
        lift.offset = travel - scrolled
        let next = lift.destination(for: travel)
        guard next != lift.target else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { lift.target = next }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    func end(scrolled: CGFloat, reduceMotion: Bool, commit: @escaping (String) -> Void) {
        guard let lift else { return }
        let origin = lift.slots[lift.source]
        let slot = lift.slots[lift.target]
        lift.settling = true
        let distance = lift.target > lift.source ? slot.maxY - origin.maxY : slot.minY - origin.minY
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) {
            lift.offset = distance - scrolled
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

/// Take the primary press before NSTableView starts selecting or dragging
/// rows. A plain click still focuses the list and opens the destination.
struct MacNavigationGrip: NSViewRepresentable {
    let reorder: MacNavigationReorder
    let key: String
    let plan: MacNavigationPlan
    var destination: MacBrowser.Destination?
    var selection: Binding<MacBrowser.Destination?>?
    let commit: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ view: Grip, context: Context) {
        view.input = self
        view.reduceMotion = reduceMotion
    }

    final class Grip: NSView {
        var input: MacNavigationGrip?
        var reduceMotion = false
        private var start: CGFloat?
        private var initialScroll: CGFloat = 0
        private var dragging = false
        private var scrollY: CGFloat { enclosingScrollView?.contentView.bounds.minY ?? 0 }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
                input.reorder.begin(key: input.key, plan: input.plan, grip: self, destination: input.destination)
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
            } else if bounds.contains(convert(event.locationInWindow, from: nil)), let destination = input.destination {
                if let table = enclosingScrollView?.documentView as? NSTableView { window?.makeFirstResponder(table) }
                input.selection?.wrappedValue = destination
            }
        }
    }
}

struct MacNavigationLift<Label: View>: ViewModifier {
    let reorder: MacNavigationReorder
    let plan: MacNavigationPlan
    @ViewBuilder let label: (MacNavigationPlan.Shortcut) -> Label
    @Environment(\.themePalette) private var palette
    @Environment(\.controlActiveState) private var active

    func body(content: Content) -> some View {
        content
            .overlay {
                if let lift = reorder.lift, let item = plan.shortcuts[lift.key] {
                    GeometryReader { proxy in
                        let bounds = proxy.frame(in: .global)
                        let shape = RoundedRectangle(cornerRadius: 9)
                        label(item)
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
            .onChange(of: plan.sections) { reorder.cancel() }
            .onChange(of: ObjectIdentifier(plan.navigation)) { reorder.cancel() }
            .onChange(of: active) { if active == .inactive { reorder.cancel() } }
            .onDisappear { reorder.cancel() }
    }
}
#endif
