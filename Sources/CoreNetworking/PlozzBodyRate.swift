import CoreModels
import Foundation

@MainActor
public enum PlozzBodyRate {
    private static var counts: [String: Int] = [:]
    private static var totals: [String: Int] = [:]
    private static var lastEmit = ContinuousClock.now
    private static var warned = false
    private static var lastRunawayEmit = ContinuousClock.now - .seconds(10)

    public static func tick(_ label: String) {  // l10n:content — developer-facing diagnostic
        counts[label, default: 0] += 1
        totals[label, default: 0] += 1

        let now = ContinuousClock.now
        let elapsed = lastEmit.duration(to: now)
        guard elapsed >= .seconds(1) else { return }
        lastEmit = now

        let seconds = max(
            0.001,
            Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) / 1e18
        )
        let perSecond = counts
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\(Int(Double($0.value) / seconds))/s" }
            .joined(separator: " ")
        let busiest = counts.max { $0.value < $1.value }
        counts.removeAll(keepingCapacity: true)

        if let busiest, Double(busiest.value) / seconds > 100 {
            if !warned {
                warned = true
                PlozzLog.boot("BodyRate RUNAWAY driver=\(busiest.key) \(perSecond)")
            }
            if lastRunawayEmit.duration(to: now) >= .seconds(3) {
                lastRunawayEmit = now
                HandoffDiagnostics.emit("BodyRate RUNAWAY driver=" + busiest.key + " " + perSecond)
            }
        }
        PlozzLog.boot("BodyRate \(perSecond)")
    }
}
