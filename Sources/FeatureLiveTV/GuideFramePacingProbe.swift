#if os(tvOS)
#if DEBUG
import FeatureLiveTVCore
import Foundation
import QuartzCore

@MainActor
final class GuideFramePacingProbe: NSObject {
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: "GuidePaceProbe") }
    static let shared = GuideFramePacingProbe()
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var windowStart: CFTimeInterval = 0
    private var frames = 0
    private var long = 0
    private var dropped = 0
    private var worst: CFTimeInterval = 0
    private var lastMotion: CFTimeInterval = 0
    private var busyObserver: CFRunLoopObserver?
    private var busyStart: CFTimeInterval = 0
    private var longestBusy: CFTimeInterval = 0
    private var maxBusy: CFTimeInterval = 0
    private var busy8 = 0
    private var busy12 = 0

    func noteMotion() {
        guard Self.isEnabled else { return }
        lastMotion = CACurrentMediaTime()
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        LiveTVFrameSpans.isRecording = true
        LiveTVFrameSpans.reset()
        startBusyObserver()
        lastTimestamp = 0
        windowStart = lastMotion
    }

    static let idleStop: CFTimeInterval = 5

    func stop() {
        LiveTVFrameSpans.isRecording = false
        link?.invalidate()
        link = nil
        if let busyObserver { CFRunLoopRemoveObserver(CFRunLoopGetMain(), busyObserver, .commonModes) }
        busyObserver = nil
    }

    private func startBusyObserver() {
        guard busyObserver == nil else { return }
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CACurrentMediaTime()
                if activity == .afterWaiting {
                    self.busyStart = now
                } else if self.busyStart > 0 {
                    self.longestBusy = max(self.longestBusy, now - self.busyStart)
                    self.busyStart = 0
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        busyObserver = observer
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        let interval = link.duration > 0 ? link.duration : 1.0 / 60
        if lastTimestamp > 0 {
            let gap = now - lastTimestamp
            frames += 1
            if gap > interval * 1.5 {
                long += 1
                dropped += max(1, Int((gap / interval).rounded()) - 1)
                NSLog("GUIDEPACE late gapMs=%.1f busyMs=%.1f sinceMotionMs=%.0f at=%.3f", gap * 1000, longestBusy * 1000,
                      max(0, lastTimestamp - lastMotion) * 1000, Date().timeIntervalSince1970)
                let spans = LiveTVFrameSpans.totals.filter { $0.value > 0.001 }.sorted { $0.value > $1.value }.prefix(8)
                    .map { String(format: "%@=%.1f", $0.key, $0.value * 1000) }.joined(separator: " ")
                NSLog("GUIDEPACE spans %@", spans)
            }
            worst = max(worst, gap)
            maxBusy = max(maxBusy, longestBusy)
            if longestBusy > 0.008 { busy8 += 1 }
            if longestBusy > 0.012 { busy12 += 1 }
        }
        lastTimestamp = now
        LiveTVFrameSpans.reset()
        longestBusy = busyStart > 0 ? CACurrentMediaTime() - busyStart : 0
        if now - windowStart >= 1 {
            flush()
            windowStart = now
        }
        if CACurrentMediaTime() - lastMotion > Self.idleStop {
            flush()
            stop()
        }
    }

    private func flush() {
        guard frames > 0 else { return }
        NSLog("GUIDEPACE frames=%ld long=%ld dropped=%ld worstMs=%.1f maxBusyMs=%.1f busy8=%ld busy12=%ld",
              frames, long, dropped, worst * 1000, maxBusy * 1000, busy8, busy12)
        maxBusy = 0
        busy8 = 0
        busy12 = 0
        frames = 0
        long = 0
        dropped = 0
        worst = 0
    }
}
#endif
#endif
