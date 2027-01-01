#if os(tvOS)
import FeatureLiveTVCore

@inline(__always)
func guideOpenTraced<T>(_ name: String, _ body: () -> T) -> T {
    #if DEBUG && os(tvOS)
    LiveTVOpenTrace.mark("\(name).begin")
    defer { LiveTVOpenTrace.mark("\(name).done") }
    #endif
    return body()
}
#endif
