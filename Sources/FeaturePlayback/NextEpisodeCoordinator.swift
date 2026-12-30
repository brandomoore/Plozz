#if canImport(AVFoundation)
import CoreModels
import CoreNetworking
import Foundation
import SwiftUI

/// Read the host's current engine on each check. Retries and subtitle changes can swap engines
/// mid-session.
@MainActor
protocol NextEpisodeCoordinatorHost: AnyObject {
    var nextEpisodeCandidate: MediaItem? { get }
    var upNextEngine: any VideoEngine { get }
    var upNextProvider: any MediaProvider { get }
    var upNextAuthoritativeRange: SourceDynamicRange? { get }
    var upNextCurrentEngineKind: PlaybackEngineKind { get }
    var upNextSourceFrameRate: Double? { get }
    var upNextBringUpStartedAt: Date? { get }
    func upNextDidPresentFirstFrame()
    func upNextResolveAndRoute(
        item: MediaItem, forceTranscode: Bool
    ) async throws -> PlayerViewModel.PrefetchedPlayback
}

extension NextEpisodeCoordinatorHost {
    func upNextDidPresentFirstFrame() {}
}

/// Prefetch once, releasing any session resolved after cancellation. Keep the startup indicator
/// until the incoming engine presents video.
@MainActor
@Observable
final class NextEpisodeCoordinator {
    @ObservationIgnored private weak var host: NextEpisodeCoordinatorHost?
    @ObservationIgnored private let controls: PlayerControlsModel
    @ObservationIgnored private let playbackSettings: PlaybackSettings
    @ObservationIgnored private let spoilerSettings: SpoilerSettings
    @ObservationIgnored private let engineFactory: EngineFactory

    /// Teardown owns the prefetched session until the incoming player consumes it.
    private(set) var prefetchedNext: PlayerViewModel.PrefetchedPlayback?

    private(set) var awaitingFirstFrame = false

    @ObservationIgnored private var nextEpisodePrefetchTask: Task<Void, Never>?
    @ObservationIgnored private var prefetchTarget: MediaItem?
    @ObservationIgnored private var isPreparingHandoff = false
    @ObservationIgnored private var didStartNextEpisodePrefetch = false
    @ObservationIgnored private var firstFrameTask: Task<Void, Never>?
    @ObservationIgnored private var lastUpNextDiagAt = Date.distantPast

    /// Seconds before the end when session-creating providers may prefetch outside terminal
    /// credits. An early manual offer is not enough.
    static let windowedNextPrefetchLeadTime: TimeInterval = 90

    init(
        host: NextEpisodeCoordinatorHost,
        controls: PlayerControlsModel,
        playbackSettings: PlaybackSettings,
        spoilerSettings: SpoilerSettings,
        engineFactory: EngineFactory
    ) {
        self.host = host
        self.controls = controls
        self.playbackSettings = playbackSettings
        self.spoilerSettings = spoilerSettings
        self.engineFactory = engineFactory
    }

    private var engine: (any VideoEngine)? { host?.upNextEngine }

    // MARK: - Next-episode prefetch (fast hand-off)

    /// Idempotent providers can resolve eagerly. Defer session-creating requests until the
    /// handoff window.
    func startNextEpisodePrefetch(trigger: String) {
        guard let host, let next = host.nextEpisodeCandidate,
              host.upNextProvider.kind != .silo,
              !isPreparingHandoff, !didStartNextEpisodePrefetch, prefetchedNext == nil,
              nextEpisodePrefetchTask == nil else { return }
        didStartNextEpisodePrefetch = true
        prefetchTarget = next
        HandoffDiagnostics.emit("prefetch START trigger=\(trigger) next=\(next.id) provider=\(host.upNextProvider.kind.rawValue) idempotent=\(host.upNextProvider.kind.playbackInfoIsIdempotent)")
        let prefetchStart = Date()
        nextEpisodePrefetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let resolved = try await self.resolveHandoffTarget(next)
                self.prefetchedNext = resolved
                HandoffDiagnostics.emit("prefetch READY next=\(next.id) engine=\(resolved.engineKind.rawValue) took=\(HandoffDiagnostics.ms(prefetchStart))")
                PlozzLog.playback.info("Prefetched next-episode playback (engine=\(resolved.engineKind.rawValue))")
            } catch is CancellationError {
            } catch {
                // Never rearm on failure. Retrying every progress tick can orphan
                // Jellyfin sessions created before an error.
                HandoffDiagnostics.emit("prefetch FAILED next=\(next.id) took=\(HandoffDiagnostics.ms(prefetchStart)) (hand-off will resolve normally)")
                PlozzLog.playback.debug("Next-episode prefetch failed (non-fatal)")
            }
            self.nextEpisodePrefetchTask = nil
        }
    }

    /// Resolve before teardown so previous and arbitrary selections can use the same
    /// display-range evidence as Next.
    func prepareHandoff(to episode: MediaItem) async -> PlayerViewModel.PrefetchedPlayback? {
        guard !Task.isCancelled, !isPreparingHandoff else { return nil }
        // Silo reaps inactive sessions even while their signed URLs remain valid. Open only
        // when playback starts.
        guard host?.upNextProvider.kind != .silo else { return nil }
        isPreparingHandoff = true
        defer { isPreparingHandoff = false }
        if let prefetchTarget, prefetchTarget.id == episode.id,
           prefetchTarget.sourceAccountID == episode.sourceAccountID,
           prefetchTarget.selectedVersionID == episode.selectedVersionID,
           prefetchTarget.explicitVersionSelection == episode.explicitVersionSelection {
            if let task = nextEpisodePrefetchTask {
                await withTaskCancellationHandler {
                    await task.value
                } onCancel: {
                    task.cancel()
                }
            }
            guard !Task.isCancelled else { return nil }
            if let ready = consumePrefetchedNext(matching: episode.id) { return ready }
        } else {
            cancelPrefetch()
        }
        guard !Task.isCancelled, let host,
              host.upNextCurrentEngineKind == .plozzigen,
              host.upNextAuthoritativeRange?.isHDR == true else { return nil }
        HandoffDiagnostics.emit("handoff PREPARE item=\(episode.id) prefetch=MISS")
        do {
            return try await resolveHandoffTarget(episode)
        } catch is CancellationError {
            return nil
        } catch {
            HandoffDiagnostics.emit("handoff PREPARE_FAILED (incoming player will resolve normally)")
            PlozzLog.playback.error("Could not prepare episode handoff; continuing with normal playback resolution.")
            return nil
        }
    }

    private func resolveHandoffTarget(
        _ episode: MediaItem
    ) async throws -> PlayerViewModel.PrefetchedPlayback {
        try Task.checkCancellation()
        guard let host else { throw CancellationError() }
        var resolved = try await host.upNextResolveAndRoute(
            item: episode, forceTranscode: false
        )
        if !Task.isCancelled, resolved.engineKind == .plozzigen,
           let probe = engineFactory.probeSourceDynamicRange {
            let range = await probe(resolved.request)
            resolved = resolved.withPrefetchedDynamicRange(range)
            HandoffDiagnostics.emit(
                "prefetch RANGE next=\(episode.id) range=\(range?.rawValue ?? "unknown") "
                    + "authority=engineHeaderProbe"
            )
        }
        if Task.isCancelled {
            await releasePrefetchedSession(resolved.request)
            throw CancellationError()
        }
        return resolved
    }

    func maybeStartWindowedNextPrefetch(trigger: String = "windowed") {
        guard let host, host.nextEpisodeCandidate != nil, prefetchedNext == nil,
              !didStartNextEpisodePrefetch, nextEpisodePrefetchTask == nil else { return }
        guard !host.upNextProvider.kind.playbackInfoIsIdempotent else { return }
        let engine = host.upNextEngine
        let duration = engine.duration
        let remaining = duration - engine.currentTime
        let windowOpen = (!controls.upNextCard.dismissed && controls.isInTerminalCredits)
            || (duration > 0 && remaining > 0 && remaining <= Self.windowedNextPrefetchLeadTime)
        guard windowOpen else { return }
        startNextEpisodePrefetch(trigger: trigger)
    }

    func logUpNextStateIfNearEnd() {
        guard let host, HandoffDiagnostics.isEnabled, host.nextEpisodeCandidate != nil else { return }
        let cDur = controls.duration
        let cCur = controls.currentSeconds
        let remaining = cDur - cCur
        let durUnknown = !(cDur.isFinite && cDur > 0)
        guard durUnknown || (remaining > 0 && remaining <= 60) else { return }
        guard Date().timeIntervalSince(lastUpNextDiagAt) >= 8 else { return }
        lastUpNextDiagAt = Date()
        let creditsStart = controls.skipSegments.segments.last { $0.kind == .credits }?.start
        HandoffDiagnostics.emit("upnext-state cDur=\(Int(cDur)) cCur=\(Int(cCur)) eDur=\(Int(host.upNextEngine.duration)) remaining=\(Int(remaining)) creditsStart=\(creditsStart.map { Int($0) }.map(String.init) ?? "none") card=\(controls.upNextCard.info != nil) show=\(playbackSettings.showUpNextCard) marker=\(controls.hasCreditsMarker) nearEndByTime=\(controls.isNearEndByTime) active=\(controls.upNextActive) presenting=\(controls.upNextCard.isPresenting) lead=\(Int(controls.upNextCard.leadSeconds))")
    }

    /// Consume synchronously before stop so teardown cannot release the incoming player's
    /// session. A mismatch falls back to normal resolution.
    func consumePrefetchedNext(matching itemID: String) -> PlayerViewModel.PrefetchedPlayback? {
        guard let prefetched = prefetchedNext, prefetched.itemID == itemID else {
            HandoffDiagnostics.emit("handoff advance next=\(itemID) prefetch=MISS (not ready — incoming player will resolve)")
            return nil
        }
        HandoffDiagnostics.emit("handoff advance next=\(itemID) prefetch=HIT engine=\(prefetched.engineKind.rawValue)")
        prefetchedNext = nil
        nextEpisodePrefetchTask = nil
        return prefetched
    }

    /// Resetting between matching Plozzigen ranges briefly switches the panel to UI refresh or
    /// SDR. Unknown ranges or a native engine require a reset.
    func shouldPreserveDisplayMode(forNext next: PlayerViewModel.PrefetchedPlayback?) -> Bool {
        guard let host else { return false }
        let preserve = keepsDisplayMode(forNext: next)
        HandoffDiagnostics.emit(
            "handoff display cur=\(host.upNextAuthoritativeRange.map { "\(HDRDisplayMode($0))" } ?? "unknown")"
                + " next=\(next?.handoffRange.map { "\(HDRDisplayMode($0))" } ?? "unknown")"
                + " curRate=\(Self.rateText(host.upNextSourceFrameRate))"
                + " nextRate=\(Self.rateText(next?.request.sourceMetadata?.video?.frameRate))"
                + " curEngine=\(host.upNextCurrentEngineKind.rawValue)"
                + " nextEngine=\(next?.engineKind.rawValue ?? "none") preserve=\(preserve)"
                + " inherit=\(expectsUnchangedDisplayMode(forNext: next))"
        )
        return preserve
    }

    private func keepsDisplayMode(forNext next: PlayerViewModel.PrefetchedPlayback?) -> Bool {
        guard let host, host.upNextCurrentEngineKind == .plozzigen, next?.engineKind == .plozzigen,
              let currentRange = host.upNextAuthoritativeRange,
              let nextRange = next?.handoffRange else { return false }
        return HDRDisplayMode(currentRange) == HDRDisplayMode(nextRange)
    }

    /// A retained range can still require a refresh-rate switch. Keep the veil unless both
    /// rates are known and match.
    func expectsUnchangedDisplayMode(forNext next: PlayerViewModel.PrefetchedPlayback?) -> Bool {
        guard keepsDisplayMode(forNext: next) else { return false }
        guard let lhs = host?.upNextSourceFrameRate, let rhs = next?.request.sourceMetadata?.video?.frameRate,
              lhs.isFinite, rhs.isFinite, lhs > 0, rhs > 0 else { return false }
        return abs(lhs - rhs) <= 0.01
    }

    private static func rateText(_ rate: Double?) -> String {
        rate.map { String(format: "%.3f", $0) } ?? "unknown"
    }

    private func releasePrefetchedSession(_ request: PlaybackRequest) async {
        HandoffDiagnostics.emit(
            "session RELEASE_INTENT origin=orphaned-prefetch"
                + " item=\(HandoffDiagnostics.correlationID(request.item.id))"
                + " session=\(HandoffDiagnostics.correlationID(request.playSessionID))"
                + " encoding=\(HandoffDiagnostics.correlationID(request.streamingSessionID))"
        )
        if request.streamingOptions != nil || (host?.upNextProvider.trackerWatchHistory?.enabled == true && request.streamingSessionID != nil),
           let provider = host?.upNextProvider as? any StreamingQualityProviding {
            await provider.releaseStreamingSession(request)
            return
        }
        guard let host, !host.upNextProvider.kind.playbackInfoIsIdempotent else { return }
        guard let sessionID = request.playSessionID, !sessionID.isEmpty else { return }
        let progress = PlaybackProgress(
            itemID: request.item.id, playSessionID: sessionID, positionSeconds: 0, isPaused: true)
        try? await host.upNextProvider.reportVideoPlayback(progress, event: .stop)
        PlozzLog.playback.info("Released orphaned prefetched next-episode session")
    }

    /// Cancel now but release unclaimed sessions after silencing the engine so network cleanup
    /// cannot delay stopping playback.
    func cancelPrefetch() {
        nextEpisodePrefetchTask?.cancel()
        nextEpisodePrefetchTask = nil
    }

    func releaseOrphanedPrefetchIfNeeded() async {
        if let orphan = prefetchedNext {
            prefetchedNext = nil
            await releasePrefetchedSession(orphan.request)
        }
    }

    func releaseSession(_ request: PlaybackRequest) async {
        await releasePrefetchedSession(request)
    }

    // MARK: - First-frame gate (single bring-up spinner)

    /// Seconds of forward movement above the buffering clock's noise floor.
    private static let firstFramePresentThreshold: TimeInterval = 0.10

    /// The center spinner covers missing video, not seeks. Prefer frame evidence even after a
    /// rewind below the resume clock; use clock advance as fallback.
    func beginAwaitingFirstFrame(resumeClock: TimeInterval) {
        guard let host else { return }
        firstFrameTask?.cancel()
        // A resume seek may not have settled yet. Its jump must not count as rendered
        // playback.
        let baselineClock = max(host.upNextEngine.currentTime, resumeClock)
        awaitingFirstFrame = !host.upNextEngine.hasPresentedVideoFrame
        guard awaitingFirstFrame else { finishFirstFrameWait(); return }
        firstFrameTask = Task { @MainActor [weak self] in
            // Poll more often than progress reports for prompt dismissal. The playback
            // watchdog owns hangs.
            while !Task.isCancelled {
                guard let self, self.awaitingFirstFrame, let host = self.host else { return }
                let engine = host.upNextEngine
                if engine.hasPresentedVideoFrame || (engine.preventsDisplaySleep
                    && engine.currentTime > baselineClock + Self.firstFramePresentThreshold) {
                    self.finishFirstFrameWait()
                    return
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    private func finishFirstFrameWait() {
        awaitingFirstFrame = false
        firstFrameTask = nil
        host?.upNextDidPresentFirstFrame()
        if let host, let start = host.upNextBringUpStartedAt {
            HandoffDiagnostics.emit("first-frame PRESENTED total=\(HandoffDiagnostics.ms(start)) engine=\(host.upNextCurrentEngineKind.rawValue)")
        }
    }

    func clearFirstFrameWait() {
        firstFrameTask?.cancel()
        firstFrameTask = nil
        awaitingFirstFrame = false
    }

    // MARK: - Up Next card

    /// Queue metadata can change the card without replacing the series-specific stream prefetch
    /// candidate.
    func updateUpNextCard(for next: MediaItem?, playlistIndex: Int? = nil) {
        guard playbackSettings.showUpNextCard, let next, !next.opensExternalSource, !next.isYouTubeTrailer else {
            controls.upNextCard.info = nil
            return
        }
        let hideThumb = spoilerSettings.shouldHideThumbnail(for: next)
        let hideText = spoilerSettings.shouldHideText(for: next)

        // Lead with the series name; only use the spoiler-filtered episode title when the
        // series is unknown.
        let showName: Text
        if next.kind == .episode, let parentTitle = next.parentTitle {
            showName = Text(verbatim: parentTitle)
        } else if hideText {
            showName = Text(spoilerSettings.maskedTitle(for: next))
        } else {
            showName = Text(verbatim: next.title)
        }
        let metaLine = Self.upNextMeta(for: next)

        // Placeholder mode must not fetch the real still. Blur mode may load it but must
        // obscure it.
        let thumbnailURLs: [URL]
        let blur: Bool
        if hideThumb, spoilerSettings.mode == .placeholder {
            thumbnailURLs = next.protectedSeriesArtworkReferences().compactMap {
                guard case .remote(let url) = $0 else { return nil }
                return url
            }
            blur = false
        } else {
            thumbnailURLs = [next.backdropURL, next.fallbackArtworkURL].compactMap { $0 }
            blur = hideThumb // blur mode (the only remaining hidden case)
        }

        controls.upNextCard.info = UpNextInfo(
            item: next, playlistIndex: playlistIndex,
            showName: showName,
            metaLine: metaLine,
            thumbnailURLs: thumbnailURLs,
            blurThumbnail: blur,
            spoilerSettings: spoilerSettings
        )
    }

    /// Season, episode number and runtime remain visible even when spoiler protection hides the
    /// still.
    static func upNextMeta(for item: MediaItem, locale: Locale = .current) -> String? {   // l10n:content — episode metadata from the server
        var parts: [String] = []
        if let season = item.seasonNumber, let episode = item.episodeNumber {
            parts.append("S\(season) · E\(episode)")
        } else if let episode = item.episodeNumber {
            parts.append("Episode \(episode)")
        }
        if let runtime = item.runtime, runtime > 0 {
            parts.append(Self.upNextRuntimeLabel(runtime, locale: locale))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func upNextRuntimeLabel(_ seconds: TimeInterval, locale: Locale = .current) -> String {   // l10n:content — locale-formatted duration
        let totalMinutes = max(0, Int(seconds / 60))
        let allowed: Set<Duration.UnitsFormatStyle.Unit> =
            totalMinutes >= 60 ? [.hours, .minutes] : [.minutes]
        return Duration.seconds(totalMinutes * 60)
            .formatted(.units(allowed: allowed, width: .narrow).locale(locale))
    }
}
#endif
