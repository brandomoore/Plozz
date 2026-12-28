#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI

/// Callback pacing, not a count of frames the compositor presented. Keep per-frame
/// work local to the link and publish one aggregate per second to SwiftUI.
struct MacHomePacing {
    struct Sample: Equatable {
        let fps: Double
        let lateCallbacks: Int
        let worstMilliseconds: Double
    }

    private var previous: TimeInterval?
    private var budget: TimeInterval = 0
    private var elapsed: TimeInterval = 0
    private var intervals = 0
    private var late = 0
    private var worst: TimeInterval = 0

    mutating func record(timestamp: TimeInterval, target: TimeInterval) -> Sample? {
        defer {
            previous = timestamp
            budget = target - timestamp
        }
        guard let previous, timestamp > previous, budget > 0 else { return nil }
        let gap = timestamp - previous
        elapsed += gap
        intervals += 1
        if gap > 1.5 * budget { late += 1 }
        worst = max(worst, gap)
        guard elapsed >= 1 else { return nil }
        let sample = Sample(fps: Double(intervals) / elapsed, lateCallbacks: late, worstMilliseconds: worst * 1_000)
        self = MacHomePacing()
        return sample
    }
}

struct MacHomeDisplayLink: NSViewRepresentable {
    @Binding var sample: MacHomePacing.Sample?

    final class Probe: NSView {
        var publish: ((MacHomePacing.Sample) -> Void)?
        private var pacing = MacHomePacing()
        private(set) var link: CADisplayLink?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func stop() {
            link?.invalidate()
            link = nil
            pacing = MacHomePacing()
        }

        @objc private func tick(_ link: CADisplayLink) {
            if let sample = pacing.record(timestamp: link.timestamp, target: link.targetTimestamp) {
                publish?(sample)
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.publish = { sample = $0 }
    }

    static func dismantleNSView(_ view: Probe, coordinator: ()) {
        view.stop()
        view.publish = nil
    }
}
#endif
