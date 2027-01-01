#if os(tvOS)
import FeatureLiveTVCore

#if DEBUG
@inline(__always) @MainActor
func frameSpan<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
    try LiveTVFrameSpans.measure(name, body)
}
#else
@inline(__always)
func frameSpan<T>(_ name: String, _ body: () throws -> T) rethrows -> T { try body() }
#endif
#endif
