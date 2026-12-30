#if canImport(UIKit)
import Foundation
import QuartzCore

@MainActor
final class ScrubDiagnostics {
    static let enabled = ProcessInfo.processInfo.environment["SCRUB_DIAG"] == "1"

    static let forceScrubRefresh = ProcessInfo.processInfo.environment["SCRUB_FORCE_60"] == "1"

    private var link: CADisplayLink?
    private var startTime: CFTimeInterval = 0

    private var lastFrameTs: CFTimeInterval = 0
    private var frames = 0
    private var hitches = 0
    private var worstFrameMs = 0.0

    private var samples = 0
    private var lastSampleTs: CFTimeInterval = 0
    private var minSampleDtMs = Double.greatestFiniteMagnitude
    private var maxSampleDtMs = 0.0

    private var totalHandlerMs = 0.0
    private var worstHandlerMs = 0.0

    private var cacheHits = 0
    private var cacheMisses = 0

    func begin() {
        guard Self.enabled else { return }
        reset()
        startTime = CACurrentMediaTime()
        let l = CADisplayLink(target: self, selector: #selector(onFrame(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    func recordSample(handlerMs: Double, cacheHit: Bool?) {
        guard Self.enabled, link != nil else { return }
        let now = CACurrentMediaTime()
        if lastSampleTs != 0 {
            let dt = (now - lastSampleTs) * 1000
            minSampleDtMs = min(minSampleDtMs, dt)
            maxSampleDtMs = max(maxSampleDtMs, dt)
        }
        lastSampleTs = now
        samples += 1
        totalHandlerMs += handlerMs
        worstHandlerMs = max(worstHandlerMs, handlerMs)
        if let cacheHit {
            if cacheHit { cacheHits += 1 } else { cacheMisses += 1 }
        }
    }

    func end(_ reason: String) {
        guard Self.enabled, link != nil else { return }
        link?.invalidate()
        link = nil
        let durMs = (CACurrentMediaTime() - startTime) * 1000
        let fps = durMs > 0 ? Double(frames) / (durMs / 1000) : 0
        let avgHandler = samples > 0 ? totalHandlerMs / Double(samples) : 0
        let minDt = minSampleDtMs == .greatestFiniteMagnitude ? 0 : minSampleDtMs
        let line = String(
            format: "scrub-diag: %@ dur=%.0fms frames=%d fps=%.1f hitches=%d worstFrame=%.1fms "
                + "samples=%d sampleDt[min/max]=%.1f/%.1fms handler[avg/worst]=%.2f/%.2fms cache[hit/miss]=%d/%d deferred=%d",
            reason, durMs, frames, fps, hitches, worstFrameMs,
            samples, minDt, maxSampleDtMs, avgHandler, worstHandlerMs,
            cacheHits, cacheMisses, samples - cacheHits - cacheMisses)
        try? FileHandle.standardOutput.write(contentsOf: Data(("PLZSCRUB " + line + "\n").utf8))
    }

    private func reset() {
        startTime = 0
        lastFrameTs = 0; frames = 0; hitches = 0; worstFrameMs = 0
        samples = 0; lastSampleTs = 0
        minSampleDtMs = .greatestFiniteMagnitude; maxSampleDtMs = 0
        totalHandlerMs = 0; worstHandlerMs = 0
        cacheHits = 0; cacheMisses = 0
    }

    static func note(_ message: String) {   // l10n:content — diagnostic log text
        guard enabled else { return }
        try? FileHandle.standardOutput.write(contentsOf: Data(("PLZSCRUB " + message + "\n").utf8))
    }

    @objc private func onFrame(_ link: CADisplayLink) {
        let now = link.timestamp
        if lastFrameTs != 0 {
            let dtMs = (now - lastFrameTs) * 1000
            let expectedMs = (link.targetTimestamp - link.timestamp) * 1000
            frames += 1
            worstFrameMs = max(worstFrameMs, dtMs)
            if expectedMs > 0, dtMs > expectedMs * 1.5 { hitches += 1 }
        }
        lastFrameTs = now
    }
}
#endif
