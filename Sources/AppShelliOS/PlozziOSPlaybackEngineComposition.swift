#if os(iOS)
import CoreModels
import EnginePlozzigen
import FeaturePlayback
import MediaTransportCore

enum PlozziOSPlaybackEngineComposition {
    @MainActor
    static func engineFactory(
        networkFileResolver: any MediaTransportNetworkFileResolving,
        authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving,
        playbackPreferences: PlaybackPreferencesStore,
        usesSystemVideoPresentation: Bool = false
    ) -> EngineFactory {
        EngineFactory(
            makeNative: {
                NativeVideoEngine(
                    style: $0,
                    authenticatedHTTPResolver: authenticatedHTTPResolver,
                    usesSystemVideoPresentation: usesSystemVideoPresentation,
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
                guard case .some(.networkFile(let locator)) =
                        request.playbackSource else {
                    return nil
                }
                // Header probes must not preempt a library scan as playback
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
    }
}
#endif
