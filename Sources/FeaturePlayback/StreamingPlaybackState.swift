import CoreModels
import Observation

@MainActor
@Observable
final class StreamingPlaybackState {
    var options: StreamingPlaybackOptions?
    var recoveringOriginal = false
    var effectiveOptions: StreamingPlaybackOptions? {
        guard recoveringOriginal, var options else { return options }
        options.quality = .original
        options.forceTranscoding = false
        return options
    }
    var forceTranscodingSelected = false
    var error: StreamingQualityError?
    var failureReport: PlaybackDiagnosticReport?
    var preparation: StreamingPreparationPhase = .requesting
    var fallbackCodec: StreamingCodecPreference?
    var sourceWasHDR = false
    var currentStream = PlaybackStreamDetails()
}
