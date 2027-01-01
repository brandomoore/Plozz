#if DEBUG
import QuartzCore

@MainActor
public enum LiveTVFrameSpans {
    public static var isRecording = false
    public private(set) static var totals: [String: Double] = [:]

    @inline(__always)
    public static func measure<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        guard isRecording else { return try body() }
        let start = CACurrentMediaTime()
        defer { totals[name, default: 0] += CACurrentMediaTime() - start }
        return try body()
    }

    @inline(__always) public static func begin() -> Double { isRecording ? CACurrentMediaTime() : 0 }

    @inline(__always) public static func end(_ name: String, _ start: Double) {
        guard start > 0 else { return }
        totals[name, default: 0] += CACurrentMediaTime() - start
    }

    public static func reset() { totals.removeAll(keepingCapacity: true) }
}

@inline(__always) @MainActor
func frameSpan<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
    try LiveTVFrameSpans.measure(name, body)
}
#else
@inline(__always)
func frameSpan<T>(_ name: String, _ body: () throws -> T) rethrows -> T { try body() }
#endif
