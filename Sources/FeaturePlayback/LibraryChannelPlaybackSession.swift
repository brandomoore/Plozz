#if canImport(AVFoundation)
import CoreModels
import Foundation
import MetadataKit
import Observation
import TraktService

public enum LibraryChannelPlaybackState: Equatable, Sendable {
    case idle, loading, playing, paused
    case unavailable(LibraryChannelError)
}

public typealias LibraryChannelCompletionSink =
    @MainActor @Sendable (LibraryChannelItem, MediaItem, UUID) async throws -> Void

public enum LibraryChannelHistoryReporting: Sendable {
    /// The application sink owns every origin, tracker, cross-server and UI mutation.
    /// Revalidate the supplied opt-in token and profile at any asynchronous commit.
    case externalCompletion(LibraryChannelCompletionSink)
    /// Compatibility path for callers without the application's mutation pipeline.
    case sourceAndTrakt(
        scrobbler: any TraktScrobbling,
        onCompleted: @MainActor @Sendable (LibraryChannelItem, MediaItem, UUID) async -> Void
    )
}

/// VOD decoder with broadcast scheduling, deliberately not PlayerViewModel:
/// no ordinary resume/progress reporting, automatic next episode or teardown scrobble.
/// Synchronous callbacks must be I/O-free when an asynchronous durable validator is supplied.
@MainActor
@Observable
public final class LibraryChannelPlaybackSession {
    public let channelID: UUID
    public let engine: any VideoEngine
    public private(set) var state: LibraryChannelPlaybackState = .idle {
        didSet {
            if state != oldValue { onStateChanged?() }
        }
    }
    public private(set) var currentSlot: LibraryChannelSlot?
    public private(set) var isDelayed = false
    public private(set) var isWatching = false
    public private(set) var historyIssue = false
    public private(set) var secondsWatched: TimeInterval = 0
    /// Reset pane-derived tracks/cues; this notification must not request another tune.
    @ObservationIgnored public var onSourceReset: (@MainActor () -> Void)?
    @ObservationIgnored public var onStateChanged: (@MainActor () -> Void)?
    @ObservationIgnored public var onPlaybackFailure: (@MainActor (LibraryChannelError) -> Void)?
    @ObservationIgnored private let schedule: @MainActor @Sendable () -> LibraryChannelSchedule?
    @ObservationIgnored private let provider: @MainActor @Sendable (LibraryChannelItem) -> (any LibraryChannelPlaybackProviding)?
    @ObservationIgnored private let authorization: @MainActor @Sendable () -> String?
    @ObservationIgnored private let validateAuthorization: (@MainActor @Sendable () async -> String?)?
    @ObservationIgnored private let historyAuthorization: @MainActor @Sendable () -> UUID?
    @ObservationIgnored private let historyReporting: LibraryChannelHistoryReporting
    @ObservationIgnored private let clock: @MainActor @Sendable () -> Date
    @ObservationIgnored private let uptime: @MainActor @Sendable () -> TimeInterval
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var timerID: UUID?
    @ObservationIgnored private var authorizationTask: Task<Void, Never>?
    @ObservationIgnored private var authorizationTaskID: UUID?
    @ObservationIgnored private var historyTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var request: PlaybackRequest?
    @ObservationIgnored private var playbackLease: LibraryChannelPlaybackLease?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var lastHeartbeat: TimeInterval?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var activeAuthorization: String?
    @ObservationIgnored private var coverage = LibraryChannelWatchCoverage(duration: 0)
    @ObservationIgnored private var coverageSlotID: String?
    @ObservationIgnored private var historyToken: UUID?
    @ObservationIgnored private var reportedCompletion = false
    @ObservationIgnored private var pausedCursor: Date?
    @ObservationIgnored private var preparedCursor: Date?
    @ObservationIgnored private var pendingReconciliation = false
    @ObservationIgnored private var intendedPause = false
    @ObservationIgnored private var completionProvider: (any LibraryChannelPlaybackProviding)?
    @ObservationIgnored private let trackPreferences: LiveChannelTrackPreferences?
    @ObservationIgnored private let originalAudioLanguage: @MainActor (MediaItem) async -> String?
    @ObservationIgnored private var loadingStarted: TimeInterval?
    private static let joinTolerance: TimeInterval = 2
    private static let maximumPlayingDrift: TimeInterval = 3

    public convenience init(
        channelID: UUID, engine: any VideoEngine,
        schedule: @escaping @MainActor @Sendable () -> LibraryChannelSchedule?,
        provider: @escaping @MainActor @Sendable (LibraryChannelItem) -> (any LibraryChannelPlaybackProviding)?,
        authorization: @escaping @MainActor @Sendable () -> String?,
        validateAuthorization: (@MainActor @Sendable () async -> String?)? = nil,
        historyAuthorization: @escaping @MainActor @Sendable () -> UUID?,
        scrobbler: any TraktScrobbling,
        onCompleted: @escaping @MainActor @Sendable (LibraryChannelItem, MediaItem, UUID) async -> Void,
        clock: @escaping @MainActor @Sendable () -> Date = { Date() },
        uptime: @escaping @MainActor @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.init(
            channelID: channelID, engine: engine, schedule: schedule, provider: provider,
            authorization: authorization, validateAuthorization: validateAuthorization,
            historyAuthorization: historyAuthorization,
            historyReporting: .sourceAndTrakt(scrobbler: scrobbler, onCompleted: onCompleted),
            clock: clock, uptime: uptime
        )
    }

    public init(
        channelID: UUID, engine: any VideoEngine,
        schedule: @escaping @MainActor @Sendable () -> LibraryChannelSchedule?,
        provider: @escaping @MainActor @Sendable (LibraryChannelItem) -> (any LibraryChannelPlaybackProviding)?,
        authorization: @escaping @MainActor @Sendable () -> String?,
        validateAuthorization: (@MainActor @Sendable () async -> String?)? = nil,
        historyAuthorization: @escaping @MainActor @Sendable () -> UUID?,
        historyReporting: LibraryChannelHistoryReporting,
        trackPreferences: LiveChannelTrackPreferences? = nil,
        originalAudioLanguage: @escaping @MainActor (MediaItem) async -> String? = {
            await ArtworkRouter.shared.originalAudioLanguage(for: $0)
        },
        clock: @escaping @MainActor @Sendable () -> Date = { Date() },
        uptime: @escaping @MainActor @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.channelID = channelID
        self.engine = engine
        self.schedule = schedule
        self.provider = provider
        self.authorization = authorization
        self.validateAuthorization = validateAuthorization
        self.historyAuthorization = historyAuthorization
        self.historyReporting = historyReporting
        self.trackPreferences = trackPreferences
        self.originalAudioLanguage = originalAudioLanguage
        self.clock = clock
        self.uptime = uptime
    }

    deinit {
        task?.cancel()
        timer?.cancel()
        authorizationTask?.cancel()
        heartbeat?.cancel()
        for task in historyTasks.values { task.cancel() }
    }

    public func setWatching(_ watching: Bool) {
        guard watching != isWatching else { return }
        sampleHistory()
        coverage.discontinuity()
        isWatching = watching
    }

    public var behindLiveSeconds: TimeInterval? {
        guard let slot = currentSlot else { return nil }
        let cursor = pausedCursor ?? slot.start.addingTimeInterval(engine.currentTime)
        return max(0, clock().timeIntervalSince(cursor))
    }

    public var navigationItem: LibraryChannelItem? {
        guard let activeAuthorization, authorization() == activeAuthorization,
              schedule() != nil, let item = currentSlot?.item, provider(item) != nil else { return nil }
        return item
    }

    /// The source remains valid and its timer will advance at the next immutable
    /// boundary. A live-pane owner must not turn this into whole-source teardown.
    public var recoverableProgrammeIssue: LibraryChannelError? {
        guard case .unavailable(let error) = state,
              activeAuthorization != nil, authorization() == activeAuthorization,
              schedule() != nil, let slot = currentSlot, provider(slot.item) != nil else { return nil }
        switch error {
        case .mediaChanged, .incompatiblePlaybackMode, .unableToJoinLive, .playbackFailed, .sourceUnavailable:
            return error
        default:
            return nil
        }
    }

    /// Follows internal boundary/seek replacements, not a captured load task.
    /// An owner cancellation still retires its own source through stopAndDrain.
    public func waitUntilSettled() async throws {
        let started = uptime()
        while true {
            try Task.checkCancellation()
            guard activeAuthorization != nil, authorization() == activeAuthorization else {
                cancelHistoryTasks()
                stop()
                fail(.authorizationChanged)
                throw LibraryChannelError.authorizationChanged
            }
            if let item = currentSlot?.item, provider(item) == nil {
                cancelHistoryTasks()
                stop()
                fail(.sourceUnavailable)
                throw LibraryChannelError.sourceUnavailable
            }
            if (state == .playing || (state == .paused && loadingStarted == nil)), engine.status == .ready {
                let stamp = generation
                do { try await validate(stamp) }
                catch is CancellationError { throw CancellationError() }
                catch {
                    if stamp != generation { continue }
                    cancelHistoryTasks()
                    stop()
                    fail(.authorizationChanged)
                    throw error
                }
                // Validation suspends; a pause, boundary or source replacement may have intervened.
                guard (state == .playing || (state == .paused && loadingStarted == nil)),
                      engine.status == .ready else { continue }
                return
            }
            switch state {
            case .unavailable(let error):
                throw error
            case .idle:
                throw CancellationError()
            case .playing, .paused, .loading:
                break
            }
            if uptime() - started >= 45 {
                generation = UUID()
                task?.cancel()
                engine.stop(preserveDisplayMode: true)
                pendingReconciliation = false
                loadingStarted = nil
                fail(.unableToJoinLive)
                throw LibraryChannelError.unableToJoinLive
            }
            try await Task.sleep(for: .milliseconds(50))
            tick()
        }
    }

    public func tune() {
        let date = clock()
        activeAuthorization = authorization()
        isDelayed = intendedPause
        pausedCursor = intendedPause ? date : nil
        startTimer()
        prepare(at: date)
    }

    public func pause() {
        guard !intendedPause else { return }
        sampleHistory()
        coverage.discontinuity()
        if let currentSlot {
            pausedCursor = state == .loading
                ? (isDelayed ? pausedCursor ?? preparedCursor ?? clock() : clock())
                : currentSlot.start.addingTimeInterval(engine.currentTime)
        } else {
            pausedCursor = clock()
        }
        isDelayed = true
        intendedPause = true
        engine.pause()
        if state != .idle { state = .paused }
        lastHeartbeat = nil
        reportTransport()
    }

    public func resume() {
        guard let cursor = pausedCursor else { return }
        guard state != .idle else {
            intendedPause = false
            lastHeartbeat = nil
            isDelayed = false
            pausedCursor = nil
            return
        }
        guard cursor >= clock().addingTimeInterval(-86_400) else {
            fail(.historyExpired)
            return
        }
        intendedPause = false
        lastHeartbeat = nil
        coverage.discontinuity()
        if case .paused = state, (currentSlot?.end ?? .distantPast) > cursor, engine.status == .ready {
            if validateAuthorization != nil {
                let stamp = generation
                task = Task { @MainActor [weak self] in
                    guard let self, await self.validateOrStop(stamp), !self.intendedPause,
                          self.state == .paused, self.engine.status == .ready else { return }
                    self.engine.play()
                    self.state = .playing
                    self.reportTransport()
                }
            } else {
                engine.play()
                state = .playing
                reportTransport()
            }
        } else {
            prepare(at: cursor)
        }
        pausedCursor = nil
    }

    public func goLive() {
        isDelayed = false
        intendedPause = false
        pausedCursor = nil
        prepare(at: clock())
    }

    public func foreground() {
        guard state != .idle else { return }
        if !isDelayed { goLive() }
        else if let cursor = pausedCursor, cursor < clock().addingTimeInterval(-86_400) {
            engine.pause()
            fail(.historyExpired)
        } else if let cursor = pausedCursor ?? currentSlot?.start.addingTimeInterval(engine.currentTime) {
            prepare(at: cursor)
        }
    }

    public func retry() {
        let cursor = pausedCursor ?? (isDelayed ? currentSlot?.start.addingTimeInterval(engine.currentTime) : nil)
        prepare(at: cursor ?? clock())
    }

    public func stop() {
        sampleHistory()
        generation = UUID()
        let previous = task
        let lease = takePlaybackLease()
        previous?.cancel()
        timer?.cancel()
        timer = nil
        timerID = nil
        authorizationTask?.cancel()
        authorizationTask = nil
        authorizationTaskID = nil
        loadingStarted = nil
        pendingReconciliation = false
        intendedPause = false
        pausedCursor = nil
        preparedCursor = nil
        isDelayed = false
        engine.onEnded = nil
        engine.onFailure = nil
        engine.stop()
        let engine = self.engine
        task = Task { @MainActor in
            if let previous { await previous.value }
            engine.stop()
            await engine.drainTransport()
            do { try await lease?.release() }
            catch { HandoffDiagnostics.emit("LIBRARY_CHANNEL event=cleanupFailed") }
        }
        currentSlot = nil
        request = nil
        completionProvider = nil
        state = .idle
    }

    public func stopAndDrain() async {
        if state != .idle { stop() }
        let cleanup = task
        if let cleanup { await cleanup.value }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let id = UUID()
        timerID = id
        timer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                guard let self, self.timerID == id, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    /// Internal for deterministic clock/engine fixtures.
    func tick() {
        guard state != .idle else { return }
        guard validateAuthorization != nil else { tickValidated(); return }
        guard authorizationTask == nil else { return }
        let stamp = generation
        let id = UUID()
        authorizationTaskID = id
        authorizationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.authorizationTaskID == id {
                    self.authorizationTask = nil
                    self.authorizationTaskID = nil
                }
            }
            guard await self.validateOrStop(stamp) else { return }
            self.tickValidated()
        }
    }

    private func tickValidated() {
        guard state != .idle else { return }
        guard activeAuthorization != nil, authorization() == activeAuthorization else {
            cancelHistoryTasks()
            stop()
            fail(.authorizationChanged)
            return
        }
        if let item = currentSlot?.item, provider(item) == nil {
            cancelHistoryTasks()
            stop()
            fail(.sourceUnavailable)
            return
        }
        sampleHistory()
        reportTransport()
        if !intendedPause, !isDelayed, let slot = currentSlot,
           clock() >= slot.end || clock() < slot.start {
            prepare(at: clock())
            return
        }
        if let loadingStarted, uptime() - loadingStarted >= 45 {
            generation = UUID()
            task?.cancel()
            engine.stop(preserveDisplayMode: true)
            pendingReconciliation = false
            self.loadingStarted = nil
            fail(.unableToJoinLive)
            return
        }
        if pendingReconciliation {
            guard engine.status == .ready, engine.isPlaybackPositionReady else { return }
            pendingReconciliation = false
            reconcileLoaded()
            return
        }
        guard !intendedPause, let currentSlot else { return }
        if !isDelayed, state == .playing, engine.status == .ready, engine.isPlaybackPositionReady,
           !engine.isPaused, engine.preventsDisplaySleep,
           abs(engine.currentTime - currentSlot.offset(at: clock())) > Self.maximumPlayingDrift {
            state = .loading
            loadingStarted = uptime()
            reconcileLoaded()
            return
        }
        if isDelayed, currentSlot.start.addingTimeInterval(engine.currentTime) < clock().addingTimeInterval(-86_400) {
            engine.pause()
            fail(.historyExpired)
        }
    }

    private func prepare(at date: Date) {
        let previous = task
        previous?.cancel()
        generation = UUID()
        let stamp = generation
        coverage.discontinuity()
        pendingReconciliation = false
        state = .loading
        loadingStarted = uptime()
        preparedCursor = date
        do {
            guard let schedule = schedule() else { throw LibraryChannelError.snapshotUnavailable }
            guard generation == stamp else { return }
            currentSlot = try schedule.slot(at: date)
            if let slot = currentSlot, coverageSlotID != slot.id {
                coverage = LibraryChannelWatchCoverage(duration: Double(slot.item.durationSeconds))
                secondsWatched = 0
                reportedCompletion = false
                coverageSlotID = slot.id
            }
            request = nil
            completionProvider = nil
        } catch {
            loadingStarted = nil
            engine.stop(preserveDisplayMode: true)
            fail(Self.playbackIssue(error))
            return
        }
        engine.onEnded = nil
        engine.onFailure = nil
        engine.pause()
        let lease = takePlaybackLease()
        onSourceReset?()
        // Cleanup belongs to this source even if the callback replaces the tune.
        guard generation == stamp else {
            Task { try? await lease?.release() }
            return
        }
        let engine = self.engine
        task = Task { @MainActor [weak self] in
            if let previous { await previous.value }
            if let lease {
                engine.stop(preserveDisplayMode: true)
                await engine.drainTransport()
                do { try await lease.release() }
                catch {
                    if let self, self.generation == stamp { self.fail(.sourceUnavailable) }
                    return
                }
            }
            guard let self, !Task.isCancelled, self.generation == stamp else { return }
            await self.load(at: date, stamp: stamp)
        }
    }

    private func load(at requestedDate: Date, stamp: UUID) async {
        var pendingLease: LibraryChannelPlaybackLease?
        do {
            try await validate(stamp)
            guard requestedDate >= clock().addingTimeInterval(-86_400) else { throw LibraryChannelError.historyExpired }
            guard let schedule = schedule() else { throw LibraryChannelError.snapshotUnavailable }
            try check(stamp)
            let slot = try schedule.slot(at: requestedDate)
            currentSlot = slot
            guard let provider = provider(slot.item) else { throw LibraryChannelError.sourceUnavailable }
            try check(stamp)
            engine.onEnded = nil
            engine.onFailure = nil
            engine.stop(preserveDisplayMode: true)
            await engine.drainTransport()
            try await validate(stamp)
            var resolved = try await provider.libraryChannelPlayback(for: slot.item)
            if resolved.playSessionID != nil {
                pendingLease = LibraryChannelPlaybackLease(provider: provider, request: resolved)
            }
            try await validate(stamp)
            guard self.provider(slot.item) != nil else { throw LibraryChannelError.sourceUnavailable }
            guard !resolved.isTranscoding, resolved.deliveryMode == .directPlay else {
                throw LibraryChannelError.incompatiblePlaybackMode
            }
            if let trackPreferences {
                var original: String?
                if trackPreferences.audioPreference == .original {
                    original = await originalAudioLanguage(resolved.item)
                    try await validate(stamp)
                    guard self.provider(slot.item) != nil else { throw LibraryChannelError.sourceUnavailable }
                }
                resolved.preferredAudioLanguages = trackPreferences.preferredAudioLanguages(originalLanguage: original)
                resolved.preferredAudioTrackID = resolved.preferredAudioTrack(in: resolved.decoderIndexedAudioTracks)?.id
                resolved.preferredSubtitleLanguages = trackPreferences.subtitleMode == .off
                    ? [] : trackPreferences.subtitleLanguage.map { [$0] } ?? []
            }
            let target = isDelayed ? pausedCursor ?? requestedDate : clock()
            let resolvedSlot = try schedule.slot(at: target)
            if resolvedSlot.id != slot.id {
                try await pendingLease?.release()
                pendingLease = nil
                prepare(at: target)
                return
            }
            resolved.startPosition = slot.offset(at: target)
            resolved.suppressOrdinaryWatchReporting = true
            request = resolved
            playbackLease = pendingLease
            pendingLease = nil
            completionProvider = provider
            engine.onEnded = { [weak self] in
                guard let self, self.generation == stamp,
                      self.authorization() == self.activeAuthorization else { return }
                self.ended()
            }
            engine.onFailure = { [weak self] error in
                guard let self, self.generation == stamp,
                      self.authorization() == self.activeAuthorization else { return }
                self.coverage.discontinuity()
                self.pendingReconciliation = false
                self.loadingStarted = nil
                self.fail(Self.playbackIssue(error))
            }
            await engine.load(request: resolved, startPosition: resolved.startPosition)
            try check(stamp)
            // Loading can autoplay; restore pause intent before validation suspends.
            if intendedPause { engine.pause() }
            try await validate(stamp)
            HandoffDiagnostics.emit(
                "LIBRARY_CHANNEL event=loaded engineReady=\(engine.status == .ready)"
                    + " positionReady=\(engine.isPlaybackPositionReady)"
                    + " position=\(engine.currentTime) requested=\(resolved.startPosition)"
            )
            if case .unavailable = state { return }
            if case .failed(let error) = engine.status { throw Self.playbackIssue(error) }
            pendingReconciliation = true
            if engine.status == .ready { reconcileLoaded() }
        } catch is CancellationError {
            try? await pendingLease?.release()
        } catch {
            try? await pendingLease?.release()
            guard stamp == generation else { return }
            engine.stop(preserveDisplayMode: true)
            loadingStarted = nil
            fail(Self.playbackIssue(error))
        }
    }

    private func reconcileLoaded() {
        guard let slot = currentSlot else { return }
        if !isDelayed, clock() >= slot.end {
            prepare(at: clock())
            return
        }
        guard engine.status == .ready, engine.isPlaybackPositionReady else {
            waitForPlaybackPosition()
            return
        }
        pendingReconciliation = false
        if intendedPause {
            engine.pause()
            let target = slot.offset(at: pausedCursor ?? preparedCursor ?? clock())
            if abs(engine.currentTime - target) > 1 {
                let stamp = generation
                task = Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.coverage.discontinuity()
                    await self.engine.seek(to: target, kind: .exact)
                    guard !Task.isCancelled, self.generation == stamp else { return }
                    guard await self.validateOrStop(stamp) else { return }
                    if case .unavailable = self.state { return }
                    guard self.engine.isPlaybackPositionReady else {
                        self.waitForPlaybackPosition()
                        return
                    }
                    self.loadingStarted = nil
                    if self.intendedPause { self.engine.pause(); self.state = .paused }
                    else { self.engine.play(); self.state = .playing }
                }
            } else {
                state = .paused
                loadingStarted = nil
            }
            return
        }
        let target = isDelayed ? engine.currentTime : slot.offset(at: clock())
        if abs(engine.currentTime - target) > 1 {
            let stamp = generation
            task = Task { @MainActor [weak self] in
                guard let self else { return }
                self.coverage.discontinuity()
                var desired = target
                for attempt in 0..<3 {
                    HandoffDiagnostics.emit(
                        "LIBRARY_CHANNEL event=joinSeek attempt=\(attempt + 1)"
                            + " position=\(self.engine.currentTime) target=\(desired)"
                    )
                    await self.engine.seek(to: desired, kind: .exact)
                    guard !Task.isCancelled, self.generation == stamp else { return }
                    guard await self.validateOrStop(stamp) else { return }
                    if !self.isDelayed, self.clock() >= slot.end { self.prepare(at: self.clock()); return }
                    guard self.engine.isPlaybackPositionReady else {
                        self.waitForPlaybackPosition()
                        return
                    }
                    let latest = self.isDelayed ? desired : slot.offset(at: self.clock())
                    if abs(latest - self.engine.currentTime) <= Self.joinTolerance { break }
                    if attempt == 2 {
                        self.engine.pause()
                        self.fail(.unableToJoinLive)
                        return
                    }
                    desired = latest
                }
                self.loadingStarted = nil
                if self.intendedPause {
                    self.engine.pause()
                    self.state = .paused
                } else if case .unavailable = self.state {
                    self.engine.pause()
                } else {
                    self.engine.play()
                    self.state = .playing
                }
            }
        } else {
            engine.play()
            state = .playing
            loadingStarted = nil
        }
    }

    private func waitForPlaybackPosition() {
        pendingReconciliation = true
        state = .loading
        if loadingStarted == nil { loadingStarted = uptime() }
    }

    private func ended() {
        sampleHistory()
        coverage.discontinuity()
        guard let slot = currentSlot else { return }
        if isDelayed { prepare(at: slot.end) }
        else if clock() >= slot.end { prepare(at: clock()) }
        else if slot.end.timeIntervalSince(clock()) <= Self.maximumPlayingDrift,
                engine.currentTime >= Double(slot.item.durationSeconds) - Self.joinTolerance {
            // A join can legitimately land slightly ahead of the broadcast clock.
            // Hold the last frame until its published boundary instead of reporting
            // a missing file or starting the next scheduled program early.
            state = .loading
            loadingStarted = uptime()
            pendingReconciliation = false
        } else {
            // A shortened/missing cut does not shift the virtual broadcast.
            engine.pause()
            fail(.mediaChanged)
        }
    }

    private func check(_ stamp: UUID) throws {
        try Task.checkCancellation()
        guard stamp == generation, activeAuthorization != nil,
              authorization() == activeAuthorization else { throw LibraryChannelError.authorizationChanged }
    }

    private func validate(_ stamp: UUID) async throws {
        try check(stamp)
        try await validateAuthority(activeAuthorization)
        try check(stamp)
    }

    private func validateAuthority(_ expected: String?) async throws {
        try Task.checkCancellation()
        guard expected != nil, authorization() == expected else { throw LibraryChannelError.authorizationChanged }
        if let validateAuthorization {
            let validated = await validateAuthorization()
            try Task.checkCancellation()
            guard validated != nil, validated == expected, authorization() == expected else {
                throw LibraryChannelError.authorizationChanged
            }
        }
    }

    private func validateOrStop(_ stamp: UUID) async -> Bool {
        do {
            try await validate(stamp)
            return true
        } catch {
            guard !Task.isCancelled, generation == stamp else { return false }
            cancelHistoryTasks()
            stop()
            fail(.authorizationChanged)
            return false
        }
    }

    private func sampleHistory() {
        let currentToken = historyAuthorization()
        if currentToken != historyToken {
            cancelHistoryTasks()
            coverage = LibraryChannelWatchCoverage(duration: Double(currentSlot?.item.durationSeconds ?? 0))
            secondsWatched = 0
            historyToken = currentToken
            reportedCompletion = false
        }
        guard currentToken != nil else { return }
        coverage.sample(
            position: engine.currentTime, instant: uptime(),
            isPlaying: isWatching && state == .playing && engine.status == .ready
                && engine.isPlaybackPositionReady && !engine.isPaused && engine.preventsDisplaySleep
        )
        secondsWatched = coverage.secondsWatched
        guard isWatching, state == .playing, coverage.isComplete, !reportedCompletion, let token = currentToken,
              let request, let scheduledItem = currentSlot?.item, let provider = completionProvider else { return }
        guard historyTasks.count < 4 else { historyIssue = true; return }
        reportedCompletion = true
        let percent = coverage.watchedPercent
        let id = UUID()
        let expectedAuthorization = activeAuthorization
        let trackerOnly = provider.trackerWatchHistory?.enabled == true
        historyTasks[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.historyTasks[id] = nil }
            guard !Task.isCancelled, self.historyAuthorization() == token,
                  expectedAuthorization != nil, self.authorization() == expectedAuthorization else { return }
            do {
                try await self.validateAuthority(expectedAuthorization)
                guard self.historyAuthorization() == token else { return }
                switch self.historyReporting {
                case .externalCompletion(let sink):
                    try await WatchMutation.$trackerOnlyAtCapture.withValue(trackerOnly) {
                        try await sink(scheduledItem, request.item, token)
                    }
                case .sourceAndTrakt(let scrobbler, let onCompleted):
                    if !trackerOnly, provider.trackerWatchHistory?.enabled != true {
                        try await provider.recordLibraryChannelCompletion(itemID: request.item.id)
                    }
                    try await self.validateAuthority(expectedAuthorization)
                    guard !Task.isCancelled, self.historyAuthorization() == token,
                          self.authorization() == expectedAuthorization else { return }
                    await scrobbler.scrobble(item: request.item, progress: percent, event: .stop)
                    try await self.validateAuthority(expectedAuthorization)
                    guard !Task.isCancelled, self.historyAuthorization() == token,
                          self.authorization() == expectedAuthorization else { return }
                    await onCompleted(scheduledItem, request.item, token)
                }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled, self.historyAuthorization() == token,
                   self.authorization() == expectedAuthorization { self.historyIssue = true }
            }
        }
    }

    private func cancelHistoryTasks() {
        for task in historyTasks.values { task.cancel() }
        historyTasks.removeAll()
    }

    private func takePlaybackLease() -> LibraryChannelPlaybackLease? {
        heartbeat?.cancel()
        heartbeat = nil
        lastHeartbeat = nil
        let lease = playbackLease
        playbackLease = nil
        return lease
    }

    private func reportTransport() {
        guard let lease = playbackLease, heartbeat == nil,
              lastHeartbeat.map({ uptime() - $0 >= 10 }) ?? true else { return }
        let position = engine.currentTime
        guard position.isFinite, position >= 0 else { return }
        lastHeartbeat = uptime()
        let stamp = generation
        let paused = intendedPause || engine.isPaused
        heartbeat = Task { @MainActor [weak self] in
            do { try await lease.report(position: position, isPaused: paused) }
            catch {
                if !Task.isCancelled, let self, self.generation == stamp {
                    self.fail(Self.playbackIssue(error))
                }
            }
            if let self, self.generation == stamp { self.heartbeat = nil }
        }
    }

    private func fail(_ error: LibraryChannelError) {
        guard state != .unavailable(error) else { return }
        loadingStarted = nil
        pendingReconciliation = false
        HandoffDiagnostics.emit(
            "LIBRARY_CHANNEL event=failure reason=\(error)"
                + " engineReady=\(engine.status == .ready)"
                + " positionReady=\(engine.isPlaybackPositionReady) position=\(engine.currentTime)"
        )
        state = .unavailable(error)
        if let lease = takePlaybackLease() {
            let previous = task
            previous?.cancel()
            let engine = self.engine
            engine.stop(preserveDisplayMode: true)
            task = Task { @MainActor in
                await previous?.value
                engine.stop(preserveDisplayMode: true)
                await engine.drainTransport()
                do { try await lease.release() }
                catch { HandoffDiagnostics.emit("LIBRARY_CHANNEL event=cleanupFailed") }
            }
        }
        onPlaybackFailure?(error)
    }

    private static func playbackIssue(_ error: any Error) -> LibraryChannelError {
        if let error = error as? LibraryChannelError { return error }
        switch error as? AppError {
        case .unauthorized, .invalidCredentials: return .authorizationChanged
        case .serverUnreachable, .rateLimited: return .sourceUnavailable
        case .notFound: return .mediaChanged
        default: return .playbackFailed
        }
    }
}
#endif
