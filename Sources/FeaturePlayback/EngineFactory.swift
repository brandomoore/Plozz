#if canImport(AVFoundation)
import Foundation
import CoreModels

/// The app injects on-device decoding so native-only clients need not link the decoder binaries.
public struct EngineFactory {
    public var makeNative: @MainActor (SubtitleStyle) -> any VideoEngine
    public var makePlozzigen: (@MainActor () -> (any VideoEngine)?)?
    /// Probe the resolved source header before stopping the outgoing engine. Catalog metadata
    /// alone cannot establish display range.
    public var probeSourceDynamicRange:
        (@Sendable (PlaybackRequest) async -> SourceDynamicRange?)?
    /// When server previews are missing, look up the live engine at extraction time to share
    /// its source and yield during starvation.
    public var makeScrubStillExtractor:
        (@MainActor (PlaybackSource, @escaping @MainActor () -> (any VideoEngine)?)
            -> (any ScrubStillExtracting)?)?

    public init(
        makeNative: @escaping @MainActor (SubtitleStyle) -> any VideoEngine = { NativeVideoEngine(style: $0) },
        makePlozzigen: (@MainActor () -> (any VideoEngine)?)? = nil,
        probeSourceDynamicRange:
            (@Sendable (PlaybackRequest) async -> SourceDynamicRange?)? = nil,
        makeScrubStillExtractor:
            (@MainActor (PlaybackSource, @escaping @MainActor () -> (any VideoEngine)?)
                -> (any ScrubStillExtracting)?)? = nil
    ) {
        self.makeNative = makeNative
        self.makePlozzigen = makePlozzigen
        self.probeSourceDynamicRange = probeSourceDynamicRange
        self.makeScrubStillExtractor = makeScrubStillExtractor
    }

    public var plozzigenAvailable: Bool { makePlozzigen != nil }

    public static let native = EngineFactory()
}
#endif
