import AetherEngine
import Combine
import CoreModels
import Foundation

extension AetherEngine {
    // A folder's clips can restart their timestamps. Open paused so the demuxer
    // establishes the title timeline before seeking across a clip boundary.
    @MainActor
    package func prepareDiscResume(
        source: MediaSource, position: Double, options: LoadOptions, audioSourceStreamIndex: Int32?,
        isCurrent: () -> Bool
    ) async throws {
        guard position.isFinite, position > 0 else { throw AppError.invalidResponse }
        var paused = options
        paused.autoplay = false
        try await load(source: source, options: paused, audioSourceStreamIndex: audioSourceStreamIndex)
        try Task.checkCancellation()
        guard isCurrent() else { return }

        let ready = $hasFirstFrameReadyForDisplay.combineLatest($state)
            .first { frame, state in
                switch state {
                case .error, .ended, .idle: true
                default: frame && state == .paused
                }
            }
            .timeout(.seconds(15), scheduler: DispatchQueue.main)
        var frames = ready.values.makeAsyncIterator()
        let result = await frames.next()
        try Task.checkCancellation()
        guard isCurrent() else { return }
        guard result?.0 == true, state == .paused else { throw AppError.invalidResponse }

        // Aether emits the outcome before returning from a paused VOD seek.
        // Let its recovery budget run; the first-frame flag outlives a stall.
        var seekID: UInt64?
        var landed = false
        let subscription = seekEvents.filter { $0.origin == .programmatic }
            .sink { event in
                if event.outcome == .began, seekID == nil { seekID = event.id }
                if event.id == seekID, case .landed = event.outcome { landed = true }
            }
        defer { subscription.cancel() }
        await seek(to: position)
        try Task.checkCancellation()
        if isCurrent(), !landed { throw AppError.invalidResponse }
    }
}
