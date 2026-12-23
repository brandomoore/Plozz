#if os(iOS)
import CoreModels
import CoreUI
import SwiftUI
import UIKit

/// The system List drag fades a snapshot over a second, dimmed copy of the row.
/// Keep a single card above the scroll view and move an empty slot underneath it.
struct HomeEditReorderScroll<Header: View, Card: View>: View {
    let rows: [HomeRowChoice]
    let viewport: PlozziOSHomeEditViewport
    let canLift: Bool
    let onScroll: () -> Void
    let onContentHeightChange: () -> Void
    let move: (IndexSet, Int) -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let card: (HomeRowChoice, Bool) -> Card

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.usesHomeRailWidth) private var usesHomeRailWidth
    @Environment(\.scenePhase) private var scenePhase
    @State private var position = ScrollPosition()
    @State private var geometry = Geometry()
    @State private var lift: HomeEditLift?
    @State private var target = 0

    // Scrolling should not invalidate the entire editor to update hit testing.
    private final class Geometry {
        var frames: [HomeRowID: CGRect] = [:]
        var scroll: ScrollGeometry?
        var viewport = CGRect.zero
    }

    private var displayedRows: [HomeRowChoice] {
        guard let lift, lift.order == rows.map(\.id), target != lift.source else { return rows }
        var result = rows
        result.insert(result.remove(at: lift.source), at: target)
        return result
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                // Keep the header's height while the lazy rows move back to Home.
                header()
                LazyVStack(spacing: 0) {
                    ForEach(displayedRows) { row in
                        ZStack {
                            if let lift, lift.id == row.id {
                                Color.clear.frame(height: lift.height)
                            } else {
                                card(row, false)
                            }
                        }
                        .modifier(PlozziOSHomeRowAnchor(id: row.id, viewport: viewport))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                            geometry.frames[row.id] = $0
                        }
                        .onDisappear { geometry.frames[row.id] = nil }
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(HomeEditHold(
                enabled: canLift && rows.count > 1, begin: begin, update: update,
                end: end, cancel: { lift = nil }
            ))
        }
        .scrollClipDisabled(usesHomeRailWidth)
        .scrollPosition($position)
        .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { previous, scroll in
            geometry.scroll = scroll
            viewport.isAtTop = scroll.contentOffset.y + scroll.contentInsets.top <= PlozziOSPageHeaderLayout.actionDiameter
            if previous.contentSize.height != scroll.contentSize.height { onContentHeightChange() }
        }
        .onScrollPhaseChange { _, phase in
            if phase == .interacting { onScroll() }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            if geometry.viewport.size != frame.size { lift = nil }
            geometry.viewport = frame
        }
        .overlay {
            if let lift, let row = rows.first(where: { $0.id == lift.id }) {
                HomeEditFloatingCard(lift: lift, tick: autoScroll) { card(row, true) }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: lift?.id) { _, new in new != nil }
        .onChange(of: rows.map(\.id)) { _, _ in lift = nil }
        .onChange(of: canLift) { _, enabled in if !enabled { lift = nil } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { lift = nil } }
        .onDisappear { lift = nil }
    }

    private func begin(_ point: CGPoint) {
        guard lift == nil, let source = rows.firstIndex(where: { row in
            guard let frame = geometry.frames[row.id] else { return false }
            return frame.inset(by: UIEdgeInsets(
                top: HomeEditCardLayout.top, left: PlozziOSPageHeaderLayout.horizontalInset,
                bottom: HomeEditCardLayout.bottom, right: PlozziOSPageHeaderLayout.horizontalInset
            )).contains(point)
        }), let frame = geometry.frames[rows[source].id] else { return }
        target = source
        lift = HomeEditLift(order: rows.map(\.id), source: source, frame: frame, point: point)
    }

    private func update(fingerY: CGFloat) {
        guard let lift, !lift.settling else { return }
        lift.fingerY = fingerY
        let center = fingerY + lift.grabOffset
        var next = target
        // Count insertion slots in the original order with the lifted row removed.
        for (original, id) in lift.order.enumerated() where original != lift.source {
            guard let frame = geometry.frames[id] else { continue }
            let index = original - (original > lift.source ? 1 : 0)
            if center > frame.midY { next = max(next, index + 1) }
            else if center < frame.midY { next = min(next, index) }
        }
        if next != target {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { target = next }
        }
    }

    private func autoScroll(_ elapsed: TimeInterval) {
        guard let lift, !lift.settling, let scroll = geometry.scroll else { return }
        let edge: CGFloat = 72
        let top = geometry.viewport.minY + scroll.contentInsets.top
        let bottom = geometry.viewport.maxY - scroll.contentInsets.bottom
        let velocity = min(1, max(0, (lift.fingerY - bottom + edge) / edge))
            - min(1, max(0, (top + edge - lift.fingerY) / edge))
        guard velocity != 0 else { return }
        let maximum = max(0, scroll.contentSize.height - scroll.containerSize.height
            + scroll.contentInsets.top + scroll.contentInsets.bottom)
        let current = scroll.contentOffset.y + scroll.contentInsets.top
        let y = min(maximum, max(0, current + velocity * 320 * elapsed))
        if y != current { position.scrollTo(y: y) }
        update(fingerY: lift.fingerY)
    }

    private func end() {
        guard let lift, !lift.settling else { return }
        guard lift.order == rows.map(\.id), let slot = geometry.frames[lift.id] else {
            self.lift = nil
            return
        }
        let destination = target
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            lift.settling = true
            lift.fingerY = slot.midY - lift.grabOffset
        } completion: {
            guard self.lift === lift else { return }
            if destination != lift.source {
                move(IndexSet(integer: lift.source), destination > lift.source ? destination + 1 : destination)
            }
            self.lift = nil
        }
    }
}

private struct HomeEditHold: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let begin: (CGPoint) -> Void
    let update: (CGFloat) -> Void
    let end: () -> Void
    let cancel: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.4
        press.delegate = context.coordinator
        return press
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began: begin(context.converter.location(in: .global))
        case .changed: update(context.converter.location(in: .global).y)
        case .ended: end()
        case .cancelled, .failed: cancel()
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            // A button can begin tracking the touch, but a scroll and a lift are exclusive.
            !(other.view is UIScrollView)
        }
    }
}

@MainActor @Observable
private final class HomeEditLift {
    let order: [HomeRowID]
    let source: Int
    let height: CGFloat
    let grabOffset: CGFloat
    var id: HomeRowID { order[source] }
    var fingerY: CGFloat
    var settling = false

    init(order: [HomeRowID], source: Int, frame: CGRect, point: CGPoint) {
        self.order = order
        self.source = source
        height = frame.height
        grabOffset = frame.midY - point.y
        fingerY = point.y
    }
}

private struct HomeEditFloatingCard<Card: View>: View {
    let lift: HomeEditLift
    let tick: (TimeInterval) -> Void
    @ViewBuilder let card: Card
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var raised = false

    var body: some View {
        GeometryReader { proxy in
            let elevated = raised && !lift.settling
            card
                .frame(width: proxy.size.width, height: lift.height)
                .shadow(color: .black.opacity(elevated ? 0.24 : 0), radius: 14, y: 6)
                .scaleEffect(reduceMotion || !elevated ? 1 : 1.025)
                .position(x: proxy.size.width / 2, y: lift.fingerY + lift.grabOffset - proxy.frame(in: .global).minY)
                .onAppear { withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) { raised = true } }
                .background {
                    TimelineView(.animation(paused: lift.settling)) { time in
                        Color.clear.onChange(of: time.date) { before, after in
                            tick(min(1.0 / 30, max(0, after.timeIntervalSince(before))))
                        }
                    }
                }
        }
    }
}
#endif
