#if canImport(AVFoundation)
import Foundation
import AVFoundation
import Observation
import CoreModels
import CoreNetworking
#if canImport(MediaPlayer)
import MediaPlayer
#endif
#if canImport(UIKit)
import UIKit
import CoreUI
#endif

public typealias MusicTrack = CoreModels.MusicTrack

private final class PrerollContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
    func resume(_ value: Bool) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }
}

@MainActor
@Observable
public final class AudioPlaybackController {
    public typealias RepeatMode = MusicRepeatMode

    public typealias StreamURLResolver = @MainActor (MusicTrack) async -> ResolvedStream?

    public typealias PlaybackReporter = @MainActor (MusicTrack, PlaybackEvent, TimeInterval, TimeInterval) async -> Void

    public typealias LyricsResolver = @MainActor (MusicTrack, LyricsResolveContext) async -> LyricsResolution

    public enum LyricsResolveContext: Sendable {
        case visible
        case prefetch
    }

    public typealias LyricsRefresher = @MainActor (MusicTrack) async -> Lyrics?

    public struct LyricsResolution: Sendable, Equatable {
        public let lyrics: Lyrics?
        public let staySilent: Bool

        public init(lyrics: Lyrics?, staySilent: Bool = false) {
            self.lyrics = lyrics
            self.staySilent = staySilent
        }
    }

    public enum LyricsState: Sendable, Equatable {
        case idle
        case loading
        case loaded(Lyrics)
        case unavailable
        case silent

        public var hasLyrics: Bool {
            if case .loaded = self { return true }
            return false
        }
    }

    public struct ResolvedStream: Sendable {
        public let url: URL
        public let quality: PlaybackQuality?
        public init(url: URL, quality: PlaybackQuality? = nil) {
            self.url = url
            self.quality = quality
        }
    }

    // MARK: Observable state

    public var queue: [MusicTrack] { playOrder.tracks }
    private var playOrder = MusicQueueOrder() {
        didSet { queueRevision &+= 1 }
    }
    @ObservationIgnored private let presentation = MusicTransportPresentation()
    public private(set) var queueRevision: Int {
        get { presentation.queueRevision }
        set { presentation.queueRevision = newValue }
    }
    public private(set) var transportGeneration: Int {
        get { presentation.transportGeneration }
        set { presentation.transportGeneration = newValue }
    }
    public private(set) var lastTransportWasBackward: Bool {
        get { presentation.lastTransportWasBackward }
        set { presentation.lastTransportWasBackward = newValue }
    }
    public private(set) var index: Int = 0
    public var isBuffering: Bool { isResolving || (isPlaying && isWaitingForData) }
    public private(set) var playbackFailed: Bool {
        get { presentation.playbackFailed }
        set { presentation.playbackFailed = newValue }
    }
    private var isResolving: Bool {
        get { presentation.isResolving }
        set { presentation.isResolving = newValue }
    }
    private var isWaitingForData: Bool {
        get { presentation.isWaitingForData }
        set { presentation.isWaitingForData = newValue }
    }
    public private(set) var isPlaying: Bool = false
    public var isShuffled: Bool { playOrder.isShuffled }
    public var repeatMode: RepeatMode = .off
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var currentQuality: PlaybackQuality?
    public private(set) var lyricsState: LyricsState = .idle
    public private(set) var playbackStartToken: Int = 0

    package struct PresentationRequest: Identifiable {
        package let id = UUID()
        package let command: SpokenPlaybackCommand
    }
    package private(set) var presentationRequest: PresentationRequest?

    func requestPresentation(_ command: SpokenPlaybackCommand) {
        guard hasActivePlayback else { return }
        presentationRequest = PresentationRequest(command: command)
    }

    package func consumePresentation(_ id: UUID) -> SpokenPlaybackCommand? {
        guard let request = presentationRequest, request.id == id else { return nil }
        presentationRequest = nil
        return request.command
    }

    public private(set) var recentPlayReportToken: Int = 0
    public var hasActivePlayback: Bool { !queue.isEmpty }

    public var currentTrack: MusicTrack? {
        queue.indices.contains(index) ? queue[index] : nil
    }

    public var upNext: [MusicTrack] {
        guard index + 1 < queue.count else { return [] }
        return Array(queue[(index + 1)...])
    }

    // MARK: Private

    private let player = AVQueuePlayer()
    @ObservationIgnored private var formatObservation: NSKeyValueObservation?
    private var resolver: StreamURLResolver?
    private var lyricsResolver: LyricsResolver?
    private var lyricsRefresher: LyricsRefresher?
    private var lyricsLoadTask: Task<Void, Never>?
    private var lyricsRefreshTask: Task<Void, Never>?
    private var lyricsPrefetchTask: Task<Void, Never>?
    private var lyricsBulkPrefetchTask: Task<Void, Never>?
    private static let bulkPrefetchSpacing: Duration = .milliseconds(1500)
    private static let maxBulkPrefetch = 30
    private static let progressReportInterval: TimeInterval = 10
    private var playSessionID: String?
    private var reporter: PlaybackReporter?
    @ObservationIgnored private let reports = MusicPlaybackReportQueue()
    @ObservationIgnored private let scrobbles = MusicPlaybackReportQueue()
    public var scrobbleObserver: PlaybackReporter?
    private var reportedTrack: MusicTrack?
    @ObservationIgnored private var countedCurrentTrack = false
    private var trackTransitionGeneration = 0
    private var lastProgressReportAt: Date?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var sessionConfigured = false
    private let nowPlaying: any NowPlayingPublishing
    private var interruptionRecoveryTask: Task<Void, Never>?
    #if canImport(MediaPlayer)
    private var currentArtwork: MPMediaItemArtwork?
    #endif
    private var artworkLoadTask: Task<Void, Never>?
    @ObservationIgnored private var artworkPolicy = ArtworkPresentationPolicy(area: .music)

    public func updateArtworkPolicy(_ policy: ArtworkPresentationPolicy) {
        let policy = policy.forArea(.music)
        guard artworkPolicy != policy else { return }
        artworkPolicy = policy
        #if canImport(MediaPlayer)
        currentArtwork = nil
        if nowPlaying.isActive, let currentTrack {
            updateNowPlayingInfo()
            loadArtwork(for: currentTrack)
        }
        #endif
    }
    /// Emptying the queue or advancing to an unbuffered item can drop the AirPlay 2 route, so
    /// preroll the next item behind the current one.
    private struct PreparedNext {
        let occurrence: Int
        var item: AVPlayerItem?
        var quality: PlaybackQuality?
    }
    private var preparedNext: PreparedNext?
    private var startTask: Task<Void, Never>?
    @ObservationIgnored private(set) var resumeTask: Task<Void, Never>?
    private let prepareBufferedOutput: @MainActor (AVPlayer) async -> Bool
    private var pendingStartOutgoingItemID: ObjectIdentifier?
    private var startPending = false
    private static let skipDebounce: Duration = .milliseconds(350)
    private var requiresBufferedRouteTransition: Bool {
        #if os(tvOS)
        true
        #elseif os(iOS)
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
        #else
        false
        #endif
    }
    private static let stuckRecoveryDelay: TimeInterval = 2.5
    private var routeChangeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var diagnosticItemObservers: [NSObjectProtocol] = []
    private var lastLoggedTimeControl: AVPlayer.TimeControlStatus?

    private var stuckSince: Date?
    private var stuckRecoveryTask: Task<Void, Never>?
    private var stalledRetryTask: Task<Void, Never>?

    public convenience init(nowPlayingPublisher: (any NowPlayingPublishing)? = nil) {
        self.init(nowPlayingPublisher: nowPlayingPublisher, prepareBufferedOutput: Self.reactivateAndPreroll)
    }

    init(nowPlayingPublisher: (any NowPlayingPublishing)?, prepareBufferedOutput: @escaping @MainActor (AVPlayer) async -> Bool) {
        self.prepareBufferedOutput = prepareBufferedOutput
        nowPlaying = nowPlayingPublisher ?? NowPlayingSession()
        player.actionAtItemEnd = .none
        installTimeObserver()
        installRouteRecoveryObservers()
        diag("session", "AudioPlaybackController init — route=\(routeSummary())")
    }

    // MARK: Diagnostics

    private func diag(_ category: String, _ message: String) {   // l10n:content — diagnostic log text
        AudioDiagnostics.shared.log(category, message)
    }

    private func routeSummary() -> String {
        #if canImport(AVFoundation) && !os(macOS)
        return AudioDiagnostics.shared.currentRouteDescription()
        #else
        return "n/a"
        #endif
    }

    private func playerStateSummary() -> String {
        let status: String
        switch player.timeControlStatus {
        case .paused: status = "paused"
        case .waitingToPlayAtSpecifiedRate: status = "waiting"
        case .playing: status = "playing"
        @unknown default: status = "unknown"
        }
        var parts = ["timeControl=\(status)", "rate=\(player.rate)", "items=\(player.items().count)"]
        if let reason = player.reasonForWaitingToPlay {
            parts.append("waitReason=\(reason.rawValue)")
        }
        if let err = player.error {
            parts.append("playerError=\(err.localizedDescription)")
        }
        if let itemErr = player.currentItem?.error {
            parts.append("itemError=\(itemErr.localizedDescription)")
        }
        return parts.joined(separator: " ")
    }

    // MARK: Public API

    public func play(
        tracks: [MusicTrack],
        startIndex: Int,
        playSessionID: String? = nil,
        resolveStreamURL: @escaping StreamURLResolver,
        resolveLyrics: LyricsResolver? = nil,
        refreshLyrics: LyricsRefresher? = nil,
        reportPlayback: PlaybackReporter? = nil
    ) {
        guard !tracks.isEmpty else { return }
        let clampedStart = min(max(startIndex, 0), tracks.count - 1)
        if hasActivePlayback, currentTrack?.isSameQueueEntry(as: tracks[clampedStart]) == true {
            if !nowPlaying.isActive { resume() }
            playbackStartToken &+= 1
            return
        }
        // Stop the outgoing track before replacing the reporter or a cross-account handoff
        // sends its stop to the new server.
        reportStopIfNeeded(position: currentTime)
        clearPreparedNext(removeFromPlayer: true)
        self.resolver = resolveStreamURL
        self.lyricsResolver = resolveLyrics
        self.lyricsRefresher = refreshLyrics
        self.reporter = reportPlayback
        self.playSessionID = playSessionID
        playOrder = MusicQueueOrder(tracks)
        self.index = clampedStart
        playbackStartToken &+= 1
        scheduleStart(debounced: false)
    }

    public func playShuffled(
        tracks: [MusicTrack],
        playSessionID: String? = nil,
        resolveStreamURL: @escaping StreamURLResolver,
        resolveLyrics: LyricsResolver? = nil,
        refreshLyrics: LyricsRefresher? = nil,
        reportPlayback: PlaybackReporter? = nil
    ) {
        guard !tracks.isEmpty else { return }
        reportStopIfNeeded(position: currentTime)
        clearPreparedNext(removeFromPlayer: true)
        self.resolver = resolveStreamURL
        self.lyricsResolver = resolveLyrics
        self.lyricsRefresher = refreshLyrics
        self.reporter = reportPlayback
        self.playSessionID = playSessionID
        playOrder = MusicQueueOrder(tracks, shuffled: true)
        self.index = 0
        playbackStartToken &+= 1
        scheduleStart(debounced: false)
    }

    public func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    public func resume() {
        guard hasActivePlayback else { return }
        enableRemoteCommands()
        guard !isResolving, resumeTask == nil else { return }
        guard let item = player.currentItem, !startPending else {
            scheduleStart(debounced: false)
            return
        }
        guard !isPlaying || (player.rate == 0 && player.timeControlStatus == .paused) else { return }
        isPlaying = true
        reportPauseState(paused: false)
        #if canImport(MediaPlayer)
        updateNowPlayingInfo()
        #endif
        if requiresBufferedRouteTransition {
            let generation = trackTransitionGeneration
            resumeTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.reactivateAndStart(
                    generation: generation,
                    path: "RESUME",
                    expectedItem: item,
                    requirePlaying: true
                )
                if !Task.isCancelled, self.trackTransitionGeneration == generation {
                    self.resumeTask = nil
                }
            }
            return
        }
        #if canImport(AVFoundation) && !os(macOS)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        player.playImmediately(atRate: 1.0)
    }

    public func pause() {
        resumeTask?.cancel()
        resumeTask = nil
        if isResolving {
            trackTransitionGeneration &+= 1
            startTask?.cancel()
            startTask = nil
            isResolving = false
            startPending = true
        }
        player.pause()
        isPlaying = false
        reportPauseState(paused: true)
        #if canImport(MediaPlayer)
        updateNowPlayingInfo()
        #endif
    }

    public func next() {
        advance(.next)
    }

    public func previous() {
        advance(.previous)
    }

    public func play(at queueIndex: Int) {
        guard queue.indices.contains(queueIndex) else { return }
        recordTransport(backward: queueIndex < index)
        index = queueIndex
        scheduleStart(debounced: false)
    }

    public func seek(to seconds: TimeInterval) async {
        guard nowPlaying.isActive, let item = player.currentItem else { return }
        resumeTask?.cancel()
        resumeTask = nil
        let generation = trackTransitionGeneration
        let target = max(0, seconds)
        diag("seek", "seek→\(String(format: "%.1f", target))s route=\(routeSummary()) preState=[\(playerStateSummary())]")
        // A zero-tolerance seek flushes the audio buffer and can silently break tvOS
        // forwarding to HomePod.
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        await player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: tolerance,
            toleranceAfter: tolerance
        )
        guard !Task.isCancelled, nowPlaying.isActive,
              generation == trackTransitionGeneration, player.currentItem === item else { return }
        if isPlaying {
            #if canImport(AVFoundation) && !os(macOS)
            // Activating an already active session does nothing, even if the HomePod
            // stream has gone silent. Pause before cycling the session to renegotiate
            // output.
            player.pause()
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setActive(true)
            #endif
            let prerolled = await Self.prerollCurrentItem(player, timeout: 1.5)
            guard !Task.isCancelled, nowPlaying.isActive, isPlaying,
                  generation == trackTransitionGeneration, player.currentItem === item else { return }
            if prerolled {
                player.playImmediately(atRate: 1.0)
            } else {
                player.play()
            }
            diag("seek", "seek recovery: deactivate→reactivate prerolled=\(prerolled) route=\(routeSummary()) postState=[\(playerStateSummary())]")
        }
        diag("seek", "seek done route=\(routeSummary()) postState=[\(playerStateSummary())]")
        currentTime = target
        #if canImport(MediaPlayer)
        updateNowPlayingInfo()
        #endif
    }

    public func toggleShuffle() {
        guard !queue.isEmpty else { return }
        index = playOrder.toggleShuffle(keeping: index)
        refreshQueueTransport()
    }

    public func cycleRepeatMode() {
        setRepeatMode(repeatMode.next)
    }

    var ownsNowPlaying: Bool { nowPlaying.isActive }

    func setRepeatMode(_ mode: RepeatMode) {
        repeatMode = mode
        refreshQueueTransport()
    }

    func enqueue(_ tracks: [MusicTrack], next: Bool) throws {
        guard let account = currentTrack?.sourceAccountID, !tracks.isEmpty,
              tracks.allSatisfy({ $0.sourceAccountID == account && !$0.id.isEmpty }) else {
            throw AppError.accessRestricted
        }
        playOrder.insert(tracks, after: index, playNext: next)
        refreshQueueTransport()
    }

    private func refreshQueueTransport() {
        clearPreparedNext(removeFromPlayer: true)
        prepareNextInQueue()
        #if canImport(MediaPlayer)
        updateNowPlayingInfo()
        #endif
    }

    public func moveUpNext(fromOffset: Int, toOffset: Int) {
        var edited = playOrder
        guard edited.moveUpNext(after: index, fromOffset: fromOffset, toOffset: toOffset) else { return }
        playOrder = edited
        refreshQueueTransport()
    }

    public func clearHistory() {
        guard index > 0 else { return }
        playOrder.clearHistory(before: index)
        index = 0
        refreshQueueTransport()
    }

    public func clearUpNext() {
        guard index + 1 < queue.count else { return }
        playOrder.clearUpNext(after: index)
        refreshQueueTransport()
    }

    public func stop() {
        presentationRequest = nil
        reportStopIfNeeded(position: currentTime)
        trackTransitionGeneration &+= 1
        startTask?.cancel()
        resumeTask?.cancel()
        resumeTask = nil
        stuckRecoveryTask?.cancel()
        stuckRecoveryTask = nil
        stalledRetryTask?.cancel()
        stalledRetryTask = nil
        stuckSince = nil
        startPending = false
        isResolving = false
        playbackFailed = false
        isWaitingForData = false
        pendingStartOutgoingItemID = nil
        player.pause()
        player.removeAllItems()
        preparedNext = nil
        isPlaying = false
        playOrder = MusicQueueOrder()
        index = 0
        currentTime = 0
        duration = 0
        formatObservation = nil
        currentQuality = nil
        lyricsLoadTask?.cancel()
        lyricsRefreshTask?.cancel()
        lyricsPrefetchTask?.cancel()
        lyricsBulkPrefetchTask?.cancel()
        lyricsState = .idle
        disableRemoteCommands()
        sessionConfigured = false
    }

    // MARK: Queue advancement

    func step(_ command: MusicTransportCommand) -> MusicQueueOrder.Step? {
        playOrder.step(command, at: index, repeatMode: repeatMode,
                       restartPrevious: command == .previous && MusicTransportCommand.restartsCurrentSong(at: currentTime))
    }

    private func advance(_ command: MusicTransportCommand) {
        guard let step = step(command) else { return }
        if command != .ended || repeatMode != .one {
            recordTransport(backward: command == .previous)
        }
        switch step {
        case .restart:
            let generation = trackTransitionGeneration
            Task { [weak self] in
                guard let self, generation == trackTransitionGeneration else { return }
                await seek(to: 0)
            }
            return
        case .play(let target):
            index = target
        case .reshuffle:
            playOrder.reshuffle(avoiding: index)
            clearPreparedNext(removeFromPlayer: true)
            index = 0
        case .finish:
            pause()
            return
        }
        scheduleStart(debounced: command != .ended)
    }

    private func handleItemDidEnd(_ item: AVPlayerItem) {
        guard nowPlaying.isActive, player.currentItem === item else { return }
        let endedDuration = item.duration.seconds
        reportStopIfNeeded(position: endedDuration.isFinite && endedDuration > 0
            ? endedDuration : (duration > 0 ? duration : currentTime))
        guard pendingStartOutgoingItemID != ObjectIdentifier(item) else {
            diag("start", "Outgoing item ended while a requested transition is pending; preserving selection")
            return
        }
        advance(.ended)
    }

    /// Rapid skips can interrupt AirPlay 2 route negotiation and disconnect the speaker.
    private func scheduleStart(debounced: Bool) {
        let bufferedRoute = requiresBufferedRouteTransition
        let debounced = debounced && bufferedRoute
        enableRemoteCommands()
        diag("skip", "scheduleStart debounced=\(debounced) index=\(index) track=\"\(currentTrack?.title ?? "nil")\" route=\(routeSummary())")
        startTask?.cancel()
        resumeTask?.cancel()
        resumeTask = nil
        trackTransitionGeneration &+= 1
        pendingStartOutgoingItemID = player.currentItem.map(ObjectIdentifier.init)
        isWaitingForData = true
        isResolving = true
        playbackFailed = false
        formatObservation = nil
        currentQuality = nil
        if !bufferedRoute {
            reportStopIfNeeded(position: currentTime)
            player.pause()
            isPlaying = true
        }
        if debounced || !bufferedRoute {
            startPending = true
            currentTime = 0
            duration = currentTrack?.duration ?? 0
        }
        startTask = Task { [weak self] in
            if debounced {
                try? await Task.sleep(for: Self.skipDebounce)
                if Task.isCancelled { return }
            }
            guard let self, !Task.isCancelled else { return }
            await self.startCurrent(reactivateRoute: debounced)
            if !Task.isCancelled {
                if bufferedRoute { self.startPending = false }
                self.isResolving = false
                self.startTask = nil
            }
        }
    }

    private func recordTransport(backward: Bool) {
        lastTransportWasBackward = backward
        transportGeneration &+= 1
    }

    public func retryPlayback() {
        guard hasActivePlayback else { return }
        scheduleStart(debounced: false)
    }

    private func startCurrent(reactivateRoute: Bool = true) async {
        guard let track = currentTrack, let resolver else { return }
        pendingStartOutgoingItemID = player.currentItem.map(ObjectIdentifier.init)
        trackTransitionGeneration &+= 1
        let generation = trackTransitionGeneration
        defer {
            if generation == trackTransitionGeneration {
                pendingStartOutgoingItemID = nil
            }
        }
        loadLyrics(for: track)

        if let prepared = preparedNext, prepared.occurrence == playOrder.occurrences[index],
           let item = prepared.item, item.status != .failed,
           player.items().count >= 2, player.items()[1] === item {
            diag("start", "FAST-PATH gen=\(generation) track=\"\(track.title)\" route=\(routeSummary()) preState=[\(playerStateSummary())]")
            reportStopIfNeeded(position: currentTime)
            enableRemoteCommands()
            currentQuality = prepared.quality
            preparedNext = nil
            if reactivateRoute && requiresBufferedRouteTransition {
                player.pause()
                player.advanceToNextItem()
                observeEnd(of: item)
                await reactivateAndStart(generation: generation, path: "FAST-PATH", expectedItem: item)
                guard generation == trackTransitionGeneration else {
                    diag("start", "FAST-PATH superseded after restart gen=\(generation) current=\(trackTransitionGeneration)")
                    return
                }
            } else {
                player.advanceToNextItem()
                observeEnd(of: item)
                if requiresBufferedRouteTransition {
                    player.play()
                } else {
                    player.playImmediately(atRate: 1.0)
                }
                diag("start", "FAST-PATH natural gapless hand-off route=\(routeSummary()) state=[\(playerStateSummary())]")
            }
            player.currentItem?.preferredForwardBufferDuration = 0
            await finishStart(track: track)
            return
        }

        currentQuality = nil
        diag("start", "HARD-PATH gen=\(generation) track=\"\(track.title)\" route=\(routeSummary()) preState=[\(playerStateSummary())] — resolving URL")
        let result = await resolver(track)
        guard !Task.isCancelled, generation == trackTransitionGeneration else { return }
        guard let resolved = result else {
            player.pause()
            isPlaying = false
            isWaitingForData = false
            playbackFailed = true
            PlozzLog.playback.error("Music stream could not be resolved")
            return
        }
        currentQuality = resolved.quality
        enableRemoteCommands()
        if !requiresBufferedRouteTransition {
            reportStopIfNeeded(position: currentTime)
            clearPreparedNext(removeFromPlayer: true)
            let item = AVPlayerItem(url: resolved.url)
            let outgoing = player.currentItem
            player.insert(item, after: outgoing)
            if outgoing != nil { player.advanceToNextItem() }
            observeEnd(of: item)
            player.playImmediately(atRate: 1.0)
            diag("start", "LOCAL-HANDOFF gen=\(generation) state=[\(playerStateSummary())]")
        } else if let current = player.currentItem {
            // Advancing to a failed item can leave AVPlayer waiting indefinitely with
            // no item to play. Resolve a fresh URL before retrying.
            var item = AVPlayerItem(url: resolved.url)
            var readyItem: AVPlayerItem?
            for attempt in 1...3 {
                item.preferredForwardBufferDuration = 30
                clearPreparedNext(removeFromPlayer: true)
                player.insert(item, after: player.currentItem)
                diag("start", "HARD-PATH inserted (attempt \(attempt)), waiting to buffer route=\(routeSummary())")
                await waitForQueuedBuffer(item)
                guard generation == trackTransitionGeneration else {
                    player.remove(item)
                    diag("start", "HARD-PATH superseded after buffering gen=\(generation) current=\(trackTransitionGeneration) — dropped item")
                    return
                }
                if item.status == .failed {
                    let err = item.error?.localizedDescription ?? "unknown"
                    player.remove(item)
                    diag("start", "HARD-PATH item FAILED attempt=\(attempt) error=\(err) — re-resolving")
                    guard attempt < 3 else { break }
                    try? await Task.sleep(for: .milliseconds(400))
                    guard generation == trackTransitionGeneration else { return }
                    guard let re = await resolver(track), generation == trackTransitionGeneration else {
                        diag("start", "HARD-PATH re-resolve failed/superseded — giving up gen=\(generation) current=\(trackTransitionGeneration)")
                        return
                    }
                    currentQuality = re.quality
                    item = AVPlayerItem(url: re.url)
                    continue
                }
                readyItem = item
                break
            }
            guard let ready = readyItem else {
                diag("start", "HARD-PATH exhausted retries — item never became ready; scheduling delayed retry gen=\(generation)")
                scheduleStalledRetry(forGeneration: generation)
                return
            }
            diag("start", "HARD-PATH buffered itemStatus=\(ready.status.rawValue) likelyToKeepUp=\(ready.isPlaybackLikelyToKeepUp) bufferFull=\(ready.isPlaybackBufferFull) — advancing")
            // A failed jump leaves the outgoing track playing. Reporting its stop
            // before a replacement is ready can lose its scrobble.
            reportStopIfNeeded(position: currentTime)
            player.pause()
            player.advanceToNextItem()
            observeEnd(of: ready)
            await reactivateAndStart(generation: generation, path: "HARD-PATH", expectedItem: ready)
            guard generation == trackTransitionGeneration else {
                diag("start", "HARD-PATH superseded after restart gen=\(generation) current=\(trackTransitionGeneration)")
                return
            }
            player.currentItem?.preferredForwardBufferDuration = 0
        } else {
            reportStopIfNeeded(position: currentTime)
            let item = AVPlayerItem(url: resolved.url)
            player.insert(item, after: nil)
            observeEnd(of: item)
            player.playImmediately(atRate: 1.0)
            diag("start", "COLD-START route=\(routeSummary()) state=[\(playerStateSummary())]")
        }
        await finishStart(track: track)
    }

    private func finishStart(track: MusicTrack) async {
        let generation = trackTransitionGeneration
        isPlaying = true
        currentTime = 0
        duration = track.duration ?? 0
        startPending = false
        isResolving = false
        isWaitingForData = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        reportStart(track)
        prepareNextInQueue()
        #if canImport(MediaPlayer)
        currentArtwork = nil
        // The tvOS Now Playing banner snapshots artwork at playback start and does not pick
        // up later updates.
        #if canImport(UIKit) && os(tvOS)
        let policy = artworkPolicy
        if let image = await bannerArtworkImage(track, policy: policy),
           !Task.isCancelled, generation == trackTransitionGeneration,
           artworkPolicy == policy,
           currentTrack?.id == track.id {
            currentArtwork = Self.makeArtwork(from: image)
        }
        #endif
        guard !Task.isCancelled, generation == trackTransitionGeneration else { return }
        updateNowPlayingInfo()
        #endif
        loadArtwork(for: track)
        observePlayingFormat()
    }

    private func prepareNextInQueue() {
        guard let resolver, case .play(let next) = step(.ended), next != index else {
            clearPreparedNext(removeFromPlayer: true)
            return
        }
        let occurrence = playOrder.occurrences[next]
        if preparedNext?.occurrence == occurrence { return }
        clearPreparedNext(removeFromPlayer: true)
        let generation = trackTransitionGeneration
        let nextTrack = queue[next]
        preparedNext = PreparedNext(occurrence: occurrence, item: nil, quality: nil)
        Task { [weak self] in
            guard let self else { return }
            guard let resolved = await resolver(nextTrack),
                  self.trackTransitionGeneration == generation,
                  self.preparedNext?.occurrence == occurrence,
                  self.preparedNext?.item == nil else { return }
            let item = AVPlayerItem(url: resolved.url)
            item.preferredForwardBufferDuration = self.requiresBufferedRouteTransition ? 30 : 0
            guard self.player.canInsert(item, after: self.player.currentItem) else {
                self.clearPreparedNext()
                return
            }
            self.player.insert(item, after: self.player.currentItem)
            self.preparedNext = PreparedNext(occurrence: occurrence, item: item, quality: resolved.quality)
        }
    }

    private func clearPreparedNext(removeFromPlayer: Bool = false) {
        if removeFromPlayer, let item = preparedNext?.item,
           player.items().contains(where: { $0 === item }) {
            player.remove(item)
        }
        preparedNext = nil
    }

    private func waitForQueuedBuffer(_ item: AVPlayerItem) async {
        let deadline = ContinuousClock.now + .seconds(8)
        while !Task.isCancelled, ContinuousClock.now < deadline {
            if item.status == .failed || item.isPlaybackLikelyToKeepUp || item.isPlaybackBufferFull { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func reactivateAndStart(
        generation: Int,
        path: String,
        expectedItem: AVPlayerItem,
        requirePlaying: Bool = false
    ) async {
        func ownsRestart() -> Bool {
            !Task.isCancelled && generation == trackTransitionGeneration && nowPlaying.isActive
                && (!requirePlaying || (isPlaying && hasActivePlayback))
                && player.currentItem === expectedItem
        }
        guard ownsRestart(), player.rate == 0 else { return }
        let deadline = ContinuousClock.now + .seconds(1.5)
        while expectedItem.status == .unknown, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
            guard ownsRestart(), player.rate == 0 else { return }
        }
        let prerolled = await prepareBufferedOutput(player)
        guard ownsRestart() else { return }
        if prerolled {
            player.playImmediately(atRate: 1.0)
        } else {
            player.play()
        }
        diag("start", "\(path) post-advance reactivated prerolled=\(prerolled) route=\(routeSummary()) state=[\(playerStateSummary())]")
    }

    private static func reactivateAndPreroll(_ player: AVPlayer) async -> Bool {
        #if canImport(AVFoundation) && !os(macOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setActive(true)
        #endif
        return await prerollCurrentItem(player, timeout: 1.5)
    }

    /// AVPlayer can only preroll a ready item, and a stalled stream may never invoke the
    /// completion handler.
    @discardableResult
    private static func prerollCurrentItem(_ player: AVPlayer, timeout: TimeInterval) async -> Bool {
        guard player.rate == 0, player.status == .readyToPlay, player.currentItem?.status == .readyToPlay else { return false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let box = PrerollContinuationBox(continuation)
            player.preroll(atRate: 1.0) { finished in
                box.resume(finished)
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                box.resume(false)
            }
        }
    }

    public func reloadCurrentTrackLyrics() {
        guard let track = currentTrack else { return }
        loadLyrics(for: track)
    }

    private func loadLyrics(for track: MusicTrack) {
        lyricsLoadTask?.cancel()
        lyricsRefreshTask?.cancel()
        lyricsPrefetchTask?.cancel()
        lyricsBulkPrefetchTask?.cancel()
        guard let lyricsResolver else {
            lyricsState = .unavailable
            return
        }
        lyricsState = .loading
        let trackID = track.id
        lyricsLoadTask = Task { [weak self] in
            let resolution = await lyricsResolver(track, .visible)
            guard !Task.isCancelled, let self else { return }
            guard self.currentTrack?.id == trackID else { return }
            let lyrics = resolution.lyrics
            let usable = (lyrics?.isEmpty == false && lyrics?.isSynced == true) ? lyrics : nil
            if let usable {
                self.lyricsState = .loaded(usable)
            } else if resolution.staySilent {
                self.lyricsState = .silent
                self.refreshLyricsInBackground(for: track)
            } else {
                self.lyricsState = .unavailable
            }
            self.prefetchNextTrackLyrics()
            self.prefetchRestOfQueueLyrics()
        }
    }

    private func refreshLyricsInBackground(for track: MusicTrack) {
        guard let lyricsRefresher else { return }
        let trackID = track.id
        lyricsRefreshTask = Task { [weak self] in
            let refreshed = await lyricsRefresher(track)
            guard !Task.isCancelled, let self else { return }
            guard self.currentTrack?.id == trackID else { return }
            guard let refreshed, !refreshed.isEmpty, refreshed.isSynced else { return }
            if case .silent = self.lyricsState {
                self.lyricsState = .loaded(refreshed)
            }
        }
    }

    private func prefetchNextTrackLyrics() {
        guard let lyricsResolver else { return }
        let nextIndex = index + 1
        guard queue.indices.contains(nextIndex) else { return }
        let nextTrack = queue[nextIndex]
        lyricsPrefetchTask = Task { @MainActor in
            _ = await lyricsResolver(nextTrack, .prefetch)
        }
    }

    private func prefetchRestOfQueueLyrics() {
        guard let lyricsResolver else { return }
        let startIndex = index + 2 // immediate-next is handled separately
        guard startIndex < queue.count else { return }
        let endIndex = min(startIndex + Self.maxBulkPrefetch, queue.count)
        let upcoming = Array(queue[startIndex..<endIndex])
        lyricsBulkPrefetchTask = Task { @MainActor [weak self] in
            for track in upcoming {
                guard !Task.isCancelled else { return }
                _ = await lyricsResolver(track, .prefetch)
                guard !Task.isCancelled else { return }
                guard let self, self.queue.contains(where: { $0.id == track.id }) else { return }
                try? await Task.sleep(for: Self.bulkPrefetchSpacing)
            }
        }
    }

    private func observePlayingFormat() {
        guard let item = player.currentItem else { return }
        let generation = trackTransitionGeneration
        formatObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self, weak item] in
                guard let self, let item, generation == self.trackTransitionGeneration,
                      self.formatObservation != nil, self.player.currentItem === item, item.status != .unknown else { return }
                self.formatObservation = nil
                guard item.status == .readyToPlay else { return }
                await self.refreshPlayingAsset(item, generation: generation)
            }
        }
    }

    private func refreshPlayingAsset(_ item: AVPlayerItem, generation: Int) async {
        let seconds = item.duration.seconds
        if seconds.isFinite, seconds > 0 {
            duration = seconds
            #if canImport(MediaPlayer)
            updateNowPlayingInfo()
            #endif
        }
        do {
            let enabled = item.tracks.filter(\.isEnabled).compactMap(\.assetTrack).filter { $0.mediaType == .audio }
            let tracks = enabled.isEmpty ? try await item.asset.loadTracks(withMediaType: .audio) : enabled
            guard tracks.count == 1, let track = tracks.first,
                  let description = try await track.load(.formatDescriptions).first,
                  let format = description.audioStreamBasicDescription,
                  !Task.isCancelled, generation == trackTransitionGeneration, player.currentItem === item else { return }
            let codec: String
            switch format.mFormatID {
            case kAudioFormatFLAC: codec = "flac"
            case kAudioFormatAppleLossless: codec = "alac"
            case kAudioFormatLinearPCM: codec = "pcm"
            case kAudioFormatEnhancedAC3: codec = "eac3"
            case kAudioFormatAC3: codec = "ac3"
            case kAudioFormatOpus: codec = "opus"
            case kAudioFormatMPEGLayer3: codec = "mp3"
            case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
                 kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD, kAudioFormatMPEG4AAC_ELD_SBR,
                 kAudioFormatMPEG4AAC_ELD_V2, kAudioFormatMPEG4AAC_Spatial: codec = "aac"
            default: return
            }
            var quality = currentQuality ?? PlaybackQuality(isDirectPlay: true)
            if (codec == "aac" || codec == "mp3") && (!quality.isDirectPlay || quality.isLossless || quality.codec == "eac3") {
                quality = PlaybackQuality(isDirectPlay: false,
                                          bitrate: quality.transcodeCodec == codec ? quality.bitrate : nil,
                                          transcodeCodec: codec)
            } else if !quality.isDirectPlay || (quality.codec != nil && quality.codec != codec) {
                quality = PlaybackQuality(isDirectPlay: true, codec: codec)
            } else {
                quality.codec = codec
            }
            if !quality.isLossless { quality.bitDepth = nil }
            if quality.isLossless {
                quality.detectedFormat = .lossless
            } else if codec == "eac3" {
                let hasAtmos = description.audioFormatList.contains { entry in
                    switch entry.mChannelLayoutTag {
                    case kAudioChannelLayoutTag_Atmos_5_1_2, kAudioChannelLayoutTag_Atmos_5_1_4,
                         kAudioChannelLayoutTag_Atmos_7_1_2, kAudioChannelLayoutTag_Atmos_7_1_4,
                         kAudioChannelLayoutTag_Atmos_9_1_6: true
                    default: false
                    }
                }
                quality.detectedFormat = hasAtmos ? .atmos : .codec("E-AC-3")
            } else {
                quality.detectedFormat = .codec(codec == "ac3" ? "AC-3" : codec.uppercased())
            }
            if let rate = Int(exactly: format.mSampleRate), rate > 0 { quality.sampleRate = rate }
            if format.mChannelsPerFrame > 0 { quality.channels = Int(format.mChannelsPerFrame) }
            currentQuality = quality
        } catch is CancellationError {
            return
        } catch {
            PlozzLog.playback.debug("Music stream format unavailable; retaining provider metadata")
        }
    }

    // MARK: Play reporting

    private func fireReport(_ event: PlaybackEvent, for track: MusicTrack, position: TimeInterval) {
        guard reporter != nil || scrobbleObserver != nil else { return }
        let reporter = reporter
        let scrobbleObserver = scrobbleObserver
        // Servers can omit track duration, and Plex skips scrobbling if the reported length
        // is zero or missing.
        let resolvedDuration = duration > 0 ? duration : (track.duration ?? 0)
        MusicReportDiagnostics.emit(
            "dispatch \(event.rawValue) pos=\(Int(position))s id=\(track.id) '\(track.title)'"
        )
        if let reporter {
            reports.enqueue(accountID: track.sourceAccountID, event: event) { [weak self] in
                await reporter(track, event, position, resolvedDuration)
                if event == .stop { self?.recentPlayReportToken &+= 1 }
            }
        }
        if let scrobbleObserver {
            scrobbles.enqueue(accountID: nil, event: event) { [weak self] in
                await scrobbleObserver(track, event, position, resolvedDuration)
                if reporter == nil, event == .stop { self?.recentPlayReportToken &+= 1 }
            }
        }
    }

    private func reportStart(_ track: MusicTrack) {
        countedCurrentTrack = false
        reportedTrack = track
        lastProgressReportAt = Date()
        fireReport(.start, for: track, position: 0)
    }

    private func reportStopIfNeeded(position: TimeInterval) {
        guard let track = reportedTrack else { return }
        reportedTrack = nil
        lastProgressReportAt = nil
        fireReport(.stop, for: track, position: position)
    }

    private func reportPauseState(paused: Bool) {
        guard let track = reportedTrack else { return }
        if !paused { lastProgressReportAt = Date() }
        fireReport(paused ? .pause : .unpause, for: track, position: currentTime)
    }

    private func maybeReportProgress() {
        guard isPlaying, let track = reportedTrack else { return }
        let now = Date()
        if let last = lastProgressReportAt,
           now.timeIntervalSince(last) < Self.progressReportInterval {
            return
        }
        lastProgressReportAt = now
        fireReport(.progress, for: track, position: currentTime)
    }

    // MARK: Observers

    private func installTimeObserver() {
        let interval = CMTime(value: 1, timescale: 4)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let tc = self.player.timeControlStatus
                self.isWaitingForData = tc == .waitingToPlayAtSpecifiedRate
                if tc != self.lastLoggedTimeControl {
                    self.lastLoggedTimeControl = tc
                    self.diag("player", "timeControl→[\(self.playerStateSummary())] route=\(self.routeSummary())")
                }
                self.detectAndRecoverStuckPlayback()
                guard !self.startPending else { return }
                let seconds = self.player.currentTime().seconds
                if tc == .playing, seconds > 0, self.reportedTrack != nil, !self.countedCurrentTrack {
                    self.countedCurrentTrack = true
                    CommunityInsights.shared.record(.music)
                }
                let previousEnabled = self.step(.previous) != nil
                if seconds.isFinite { self.currentTime = seconds }
                #if canImport(MediaPlayer)
                if previousEnabled != (self.step(.previous) != nil) { self.updateNowPlayingInfo() }
                #endif
                if self.duration == 0, let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 {
                    self.duration = d
                }
                self.maybeReportProgress()
            }
        }
    }

    private func observeEnd(of item: AVPlayerItem) {
        pendingStartOutgoingItemID = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let item else { return }
                self?.handleItemDidEnd(item)
            }
        }
    }

    // MARK: Audio session

    private func detectAndRecoverStuckPlayback() {
        guard isPlaying, hasActivePlayback, !startPending,
              stuckRecoveryTask == nil, stalledRetryTask == nil else {
            stuckSince = nil
            return
        }
        let stuck: Bool
        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
           player.reasonForWaitingToPlay == .some(.noItemToPlay) {
            stuck = true
        } else if player.currentItem?.status == .failed {
            stuck = true
        } else {
            stuck = false
        }
        guard stuck else {
            stuckSince = nil
            return
        }
        let now = Date()
        guard let since = stuckSince else {
            stuckSince = now
            return
        }
        guard now.timeIntervalSince(since) >= Self.stuckRecoveryDelay else { return }
        diag("recover", "stuck \(String(format: "%.1f", now.timeIntervalSince(since)))s [\(playerStateSummary())] — reloading current track")
        reloadCurrentTrackAfterStall()
    }

    private func reloadCurrentTrackAfterStall() {
        stuckSince = nil
        stuckRecoveryTask?.cancel()
        stuckRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.clearPreparedNext(removeFromPlayer: true)
            await self.startCurrent(reactivateRoute: true)
            self.stuckRecoveryTask = nil
        }
    }

    private func scheduleStalledRetry(forGeneration generation: Int) {
        stalledRetryTask?.cancel()
        stalledRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.stuckRecoveryDelay))
            guard let self, !Task.isCancelled else { return }
            self.stalledRetryTask = nil
            guard generation == self.trackTransitionGeneration,
                  self.isPlaying, self.hasActivePlayback else { return }
            self.diag("recover", "stalled-retry firing for gen=\(generation) — reloading current track")
            self.clearPreparedNext(removeFromPlayer: true)
            await self.startCurrent(reactivateRoute: true)
        }
    }


    private func configureSessionIfNeeded() {
        guard !sessionConfigured else { return }
        #if canImport(AVFoundation) && !os(macOS)
        do {
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
            } catch {
                try session.setCategory(.playback, mode: .default)
            }
            do {
                try session.setSupportsMultichannelContent(true)
            } catch {
                PlozzLog.playback.debug("Music multichannel capability unavailable; using system routing")
            }
            try session.setActive(true)
            sessionConfigured = true
        } catch {
            PlozzLog.playback.error("Music audio session activation failed")
        }
        #endif
    }

    private func installRouteRecoveryObservers() {
        #if canImport(AVFoundation) && !os(macOS)
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        routeChangeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.handleRouteChange(note) }
        }
        interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.handleInterruption(note) }
        }
        for name in [Notification.Name.AVPlayerItemPlaybackStalled,
                     .AVPlayerItemFailedToPlayToEndTime,
                     .AVPlayerItemNewErrorLogEntry] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { self?.handlePlayerItemDiagnostic(name, note) }
            }
            diagnosticItemObservers.append(token)
        }
        for name in [AVAudioSession.mediaServicesWereResetNotification,
                     AVAudioSession.mediaServicesWereLostNotification] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.diag("mediaserver", "\(name.rawValue) route=\(self.routeSummary()) state=[\(self.playerStateSummary())]")
                    if name == AVAudioSession.mediaServicesWereResetNotification {
                        self.sessionConfigured = false
                        guard self.nowPlaying.isActive else { return }
                        self.configureSessionIfNeeded()
                        self.attemptPlaybackRecovery()
                    }
                }
            }
            diagnosticItemObservers.append(token)
        }
        #endif
    }

    #if canImport(AVFoundation) && !os(macOS)
    private func handlePlayerItemDiagnostic(_ name: Notification.Name, _ note: Notification) {
        var detail = ""
        if name == .AVPlayerItemFailedToPlayToEndTime,
           let err = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error {
            detail = " error=\(err.localizedDescription)"
        } else if name == .AVPlayerItemNewErrorLogEntry,
                  let item = note.object as? AVPlayerItem,
                  let entry = item.errorLog()?.events.last {
            detail = " errorLog=[status=\(entry.errorStatusCode) domain=\(entry.errorDomain) \(entry.errorComment ?? "")]"
        }
        diag("itemevent", "\(name.rawValue)\(detail) route=\(routeSummary()) state=[\(playerStateSummary())]")
    }
    #endif

    #if canImport(AVFoundation) && !os(macOS)
    private func handleRouteChange(_ note: Notification) {
        let reasonRaw = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 999
        let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw)
        let reasonName: String
        switch reason {
        case .unknown: reasonName = "unknown"
        case .newDeviceAvailable: reasonName = "newDeviceAvailable"
        case .oldDeviceUnavailable: reasonName = "oldDeviceUnavailable"
        case .categoryChange: reasonName = "categoryChange"
        case .override: reasonName = "override"
        case .wakeFromSleep: reasonName = "wakeFromSleep"
        case .noSuitableRouteForCategory: reasonName = "noSuitableRouteForCategory"
        case .routeConfigurationChange: reasonName = "routeConfigurationChange"
        case .none: reasonName = "raw(\(reasonRaw))"
        @unknown default: reasonName = "unknown(\(reasonRaw))"
        }
        var line = "reason=\(reasonName) now=\(routeSummary())"
        if let prev = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription {
            let prevOuts = prev.outputs.map { "\($0.portType.rawValue):\"\($0.portName)\"" }.joined(separator: " + ")
            line += " prev=\(prevOuts.isEmpty ? "<none>" : prevOuts)"
        }
        line += " state=[\(playerStateSummary())]"
        diag("route", line)
        // AirPlay 2 sends route configuration changes during normal transitions.
        // Reactivating the session then can disconnect the speaker.
    }

    private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        switch type {
        case .began:
            diag("interrupt", "BEGAN reason=\(interruptionReasonName(info)) route=\(routeSummary()) isPlaying=\(isPlaying) state=[\(playerStateSummary())]")
            // A tvOS AirPlay interruption can lack a matching end notification even
            // while the player reports that it is playing.
            if isPlaying, hasActivePlayback {
                scheduleInterruptionRecovery()
            }
        case .ended:
            let options = AVAudioSession.InterruptionOptions(
                rawValue: info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            )
            diag("interrupt", "ENDED reason=\(interruptionReasonName(info)) shouldResume=\(options.contains(.shouldResume)) route=\(routeSummary()) isPlaying=\(isPlaying) state=[\(playerStateSummary())]")
            interruptionRecoveryTask?.cancel()
            interruptionRecoveryTask = nil
            attemptPlaybackRecovery()
        @unknown default:
            break
        }
    }

    private func interruptionReasonName(_ info: [AnyHashable: Any]) -> String {
        // The tvOS 26 SDK marks `AVAudioSessionInterruptionReasonKey` unavailable, but the
        // tvOS 27 runtime supplies the value under this string key.
        guard let raw = info["AVAudioSessionInterruptionReason"] as? UInt else { return "none" }
        switch AVAudioSession.InterruptionReason(rawValue: raw) {
        case .default: return "default"
        case .routeDisconnected: return "routeDisconnected"
        default: return "raw(\(raw))"
        }
    }

    private func attemptPlaybackRecovery() {
        guard hasActivePlayback, isPlaying, !isResolving, !startPending else {
            diag("recover", "skipped (hasActivePlayback=\(hasActivePlayback) isPlaying=\(isPlaying))")
            return
        }
        diag("recover", "attempting: setActive(true) + play route=\(routeSummary()) state=[\(playerStateSummary())]")
        try? AVAudioSession.sharedInstance().setActive(true)
        if player.timeControlStatus != .playing {
            player.play()
        }
    }

    private func scheduleInterruptionRecovery() {
        interruptionRecoveryTask?.cancel()
        interruptionRecoveryTask = Task { @MainActor [weak self] in
            let session = AVAudioSession.sharedInstance()
            for attempt in 1...8 {
                try? await Task.sleep(nanoseconds: 600_000_000) // 0.6s between tries
                guard let self, !Task.isCancelled else { return }
                guard self.isPlaying, self.hasActivePlayback, !self.isResolving, !self.startPending else {
                    self.diag("recover", "began-recovery stop (isPlaying=\(self.isPlaying) hasActivePlayback=\(self.hasActivePlayback))")
                    return
                }
                do {
                    try session.setActive(true)
                    self.player.playImmediately(atRate: 1.0)
                    self.diag("recover", "began-recovery attempt=\(attempt) reclaimed+nudged route=\(self.routeSummary()) state=[\(self.playerStateSummary())]")
                    self.interruptionRecoveryTask = nil
                    return
                } catch {
                    self.diag("recover", "began-recovery attempt=\(attempt) setActive failed=\(error.localizedDescription) route=\(self.routeSummary())")
                }
            }
            self?.diag("recover", "began-recovery exhausted (8 attempts)")
            self?.interruptionRecoveryTask = nil
        }
    }
    #endif


    // MARK: Now Playing + remote commands

    #if canImport(MediaPlayer)
    private func updateNowPlayingInfo() {
        guard nowPlaying.isActive else { return }
        guard let track = currentTrack else {
            nowPlaying.invalidate()
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let artist = track.artistName { info[MPMediaItemPropertyArtist] = artist }
        if let album = track.albumTitle { info[MPMediaItemPropertyAlbumTitle] = album }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let currentArtwork { info[MPMediaItemPropertyArtwork] = currentArtwork }
        nowPlaying.bind(player: player)
        nowPlaying.publish(
            info, state: isPlaying ? .playing : .paused,
            transport: .init(
                canSeek: duration.isFinite && duration > 0,
                hasNext: step(.next) != nil,
                hasPrevious: step(.previous) != nil
            )
        )
    }
    #endif

    private func enableRemoteCommands() {
        #if canImport(MediaPlayer)
        guard !nowPlaying.isActive else { return }
        nowPlaying.activate(
            onCommand: { [weak self] command in
                guard let self else { return }
                switch command {
                case .play: resume()
                case .pause: pause()
                case .togglePlayPause: togglePlayPause()
                case .stop: stop()
                case .nextTrack: next()
                case .previousTrack: previous()
                case .seek(let seconds):
                    Task { [weak self] in
                        guard let self, nowPlaying.isActive else { return }
                        await seek(to: min(duration, max(0, seconds)))
                    }
                case .skip: break
                }
            },
            onResigned: { [weak self] in self?.relinquishNowPlaying() }
        )
        nowPlaying.bind(player: player)
        configureSessionIfNeeded()
        #endif
    }

    #if os(tvOS)
    package func suspendForSpeakerTest() {
        guard nowPlaying.isActive else { return }
        disableRemoteCommands()
        relinquishNowPlaying()
    }
    #endif

    private func relinquishNowPlaying() {
        trackTransitionGeneration &+= 1
        if startTask != nil { startPending = true }
        startTask?.cancel()
        startTask = nil
        pendingStartOutgoingItemID = nil
        stuckRecoveryTask?.cancel()
        stuckRecoveryTask = nil
        stalledRetryTask?.cancel()
        stalledRetryTask = nil
        interruptionRecoveryTask?.cancel()
        interruptionRecoveryTask = nil
        artworkLoadTask?.cancel()
        artworkLoadTask = nil
        pause()
        sessionConfigured = false
    }

    private func disableRemoteCommands() {
        #if canImport(MediaPlayer)
        nowPlaying.invalidate()
        artworkLoadTask?.cancel()
        artworkLoadTask = nil
        currentArtwork = nil
        #endif
    }

    private func loadArtwork(for track: MusicTrack) {
        #if canImport(MediaPlayer) && canImport(UIKit)
        artworkLoadTask?.cancel()
        let policy = artworkPolicy
        let trackID = track.id
        artworkLoadTask = Task { [weak self] in
            guard let selected = await MusicArtworkFallback.resolveTrack(track, policy: policy) else { return }
            let artwork = Self.makeArtwork(from: selected.image)
            await MainActor.run {
                guard !Task.isCancelled, let self, self.nowPlaying.isActive,
                      self.currentTrack?.id == trackID,
                      self.currentTrack?.sourceAccountID == track.sourceAccountID,
                      self.artworkPolicy == policy else { return }
                self.currentArtwork = artwork
                self.updateNowPlayingInfo()
            }
        }
        #endif
    }

    #if canImport(MediaPlayer) && canImport(UIKit)
    private func bannerArtworkImage(_ track: MusicTrack, policy: ArtworkPresentationPolicy) async -> UIImage? {
        return await withTaskGroup(of: UIImage?.self) { group in
            group.addTask { await MusicArtworkFallback.resolveTrack(track, policy: policy)?.image }
            group.addTask { try? await Task.sleep(nanoseconds: 700_000_000); return nil }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    /// Now Playing can silently discard artwork if the returned image does not match the
    /// requested size.
    private nonisolated static func makeArtwork(from image: UIImage) -> MPMediaItemArtwork {
        NowPlayingSession.artwork(from: image)
    }
    #endif
}

@MainActor
final class MusicPlaybackReportQueue {
    private struct Report {
        let event: PlaybackEvent
        let send: @MainActor () async -> Void
    }

    private final class Lane {
        var pending: [Report] = []
    }

    private var lanes: [String: Lane] = [:]

    func enqueue(accountID: String?, event: PlaybackEvent, send: @escaping @MainActor () async -> Void) {
        let key = accountID ?? ""
        let existing = lanes[key]
        let lane = existing ?? Lane()
        if event == .progress || event == .stop {
            lane.pending.removeAll { $0.event == .progress }
        }
        lane.pending.append(Report(event: event, send: send))
        guard existing == nil else { return }
        lanes[key] = lane
        Task { [weak self] in
            while !lane.pending.isEmpty {
                let report = lane.pending.removeFirst()
                await report.send()
            }
            self?.lanes[key] = nil
        }
    }
}
#endif
