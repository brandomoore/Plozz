#if canImport(SwiftUI)
import CoreModels
import FeaturePlayback
import MediaTransportCore
#if canImport(UIKit)
import EnginePlozzigen
#endif

/// Gate capability advertising and engine routing together. A server may send raw media that the
/// native player cannot decode.
enum HybridPlayback {
    static var enabled: Bool {
        #if canImport(UIKit)
        return true
        #else
        return false
        #endif
    }

    @MainActor
    static func engineFactory(
        networkFileResolver: any MediaTransportNetworkFileResolving,
        authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving,
        playbackPreferences: PlaybackPreferencesStore
    ) -> EngineFactory {
        #if canImport(UIKit)
        return EngineFactory(
            makeNative: {
                NativeVideoEngine(
                    style: $0,
                    authenticatedHTTPResolver: authenticatedHTTPResolver,
                    activePictureAnalyzer: PlozzigenNativePictureAnalyzer(),
                    playbackPreferences: playbackPreferences, gainReader: PlozzigenNativeGain.read,
                    makeGainHLSAsset: PlozzigenNativeGain.makeHLSAsset
                )
            },
            makePlozzigen: {
                PlozzigenVideoEngineFactory.makeEngine(
                    networkFileResolver: networkFileResolver,
                    authenticatedHTTPResolver: authenticatedHTTPResolver,
                    playbackPreferences: playbackPreferences
                )
            },
            probeSourceDynamicRange: { request in
                guard case .some(.networkFile(let locator)) = request.playbackSource else {
                    return nil
                }
                // A header probe must not preempt a library scan as playback
                // admission does.
                let prober = PlozzigenNetworkFileStreamProber(
                    resolver: networkFileResolver.withoutPlaybackAdmission()
                )
                guard let facts = await prober.probe(locator: locator) else {
                    return nil
                }
                return SourceDynamicRange.classify(
                    videoRangeType: facts.videoRangeType
                )
            },
            makeScrubStillExtractor: { source, activeEngine in
                PlozzigenScrubStillExtractor(
                    source: source,
                    activeEngine: activeEngine,
                    authenticatedHTTPResolver: authenticatedHTTPResolver
                )
            }
        )
        #else
        return .native
        #endif
    }
}
#endif
