import AVFAudio
import CoreModels
import Foundation
import Observation
import ShazamKit

/// The tap supplies mono Float32 PCM at 48 kHz with timestamps on the source timeline.
public struct SongTapChunk: @unchecked Sendable {
    public let buffer: AVAudioPCMBuffer
    public let sourceTime: Double
    public let discontinuity: Bool
    public init(buffer: AVAudioPCMBuffer, sourceTime: Double, discontinuity: Bool = false) {
        self.buffer = buffer
        self.sourceTime = sourceTime
        self.discontinuity = discontinuity
    }
}

public struct SongMatch: Equatable, Sendable {
    public let title: String // l10n:content - Shazam-provided song title.
    public let artist: String?
    public let artworkURL: URL?
    public let appleMusicURL: URL?

    public init(title: String, artist: String?, artworkURL: URL?, appleMusicURL: URL?) {
        self.title = title
        self.artist = artist
        self.artworkURL = artworkURL
        self.appleMusicURL = appleMusicURL
    }
}

public enum SongIDState: Equatable, Sendable {
    case idle
    case found(SongMatch)
}

@MainActor @Observable
public final class SongRecognitionModel {
    public var state: SongIDState = .idle
    public var isAvailable = false

    @ObservationIgnored private let now: @MainActor () -> TimeInterval
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var remaining: TimeInterval = 0
    @ObservationIgnored private var startedAt: TimeInterval?
    @ObservationIgnored private var generation = 0

    package init(
        now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.now = now
        self.sleep = sleep
    }

    deinit { expiry?.cancel() }

    public func heard(_ song: SongMatch?) {
        pauseExpiry()
        let next = song.map(SongIDState.found) ?? .idle
        if state != next { state = next }
        remaining = song == nil ? 0 : SongRecognizer.linger
        resumeExpiry()
    }

    func pauseExpiry() {
        if let startedAt { remaining = max(0, remaining - (now() - startedAt)) }
        startedAt = nil
        generation += 1
        expiry?.cancel()
        expiry = nil
    }

    func resumeExpiry() {
        guard expiry == nil, case .found = state else { return }
        guard remaining > 0 else { state = .idle; return }
        startedAt = now()
        let generation = generation, delay = remaining, sleep = sleep
        expiry = Task { [weak self] in
            do { try await sleep(.seconds(delay)) }
            catch is CancellationError { return }
            catch {
                HandoffDiagnostics.emit("songid EXPIRY_WAIT_FAILED")
            }
            guard !Task.isCancelled, self?.generation == generation else { return }
            self?.state = .idle
            self?.remaining = 0
            self?.startedAt = nil
            self?.expiry = nil
        }
    }
}

struct SongAudioPacer {
    private(set) var playhead = -Double.infinity

    mutating func wait(
        until end: TimeInterval,
        playbackTime: @MainActor @Sendable () -> TimeInterval
    ) async throws -> Bool {
        guard end.isFinite else { return false }
        while end > playhead + 0.05 {
            try OfflineMode.shared.requireNetworkAccess()
            playhead = await playbackTime()
            guard playhead.isFinite else { return false }
            if end > playhead + 0.05 { try await Task.sleep(for: .milliseconds(100)) }
        }
        try Task.checkCancellation()
        return true
    }
}

enum SongRecognizer {
    enum StopReason: Equatable, Sendable {
        case ended, failed, discontinuity
    }

    static let linger: TimeInterval = 25

    static func watch(
        _ stream: AsyncStream<SongTapChunk>,
        makeSession: @Sendable () -> SHSession = { SHSession() },
        playbackTime: (@MainActor @Sendable () -> TimeInterval)? = nil,
        didFeed: (@Sendable (SongTapChunk, TimeInterval?) -> Void)? = nil,
        didMatch: (@Sendable () -> Void)? = nil,
        report: @escaping @MainActor @Sendable (SongMatch?) -> Void
    ) async -> StopReason {
        guard !OfflineMode.shared.isEnabled else { return .ended }
        let session = makeSession()
        let reason = await withTaskGroup(of: StopReason.self) { group in
            group.addTask {
                var current: SongMatch?
                var lastHeard = -TimeInterval.infinity
                var confirmation = SongConfirmation()
                for await result in session.results {
                    if Task.isCancelled || OfflineMode.shared.isEnabled { return .ended }
                    switch result {
                    case let .match(match):
                        didMatch?()
                        let first = match.mediaItems.first
                        guard let item = first, let title = item.title,
                              isSong(title: title, genres: item.genres) else { continue }
                        let song = SongMatch(
                            title: title, artist: item.artist,
                            artworkURL: item.artworkURL, appleMusicURL: item.appleMusicURL
                        )
                        let now = ProcessInfo.processInfo.systemUptime
                        let offset = item.predictedCurrentMatchOffset
                        let key = "\(title)|\(item.artist ?? "")"
                        if now - lastHeard > linger { current = nil }
                        if song == current {
                            lastHeard = now
                            await report(song)
                            continue
                        }
                        let sourceTime = await playbackTime?() ?? now
                        guard confirmation.confirms(key: key, offset: offset, at: sourceTime) else { continue }
                        lastHeard = now
                        current = song
                        HandoffDiagnostics.emit("songid SHOW")
                        await report(song)
                    case let .error(error, _):
                        let code = "\((error as NSError).domain)#\((error as NSError).code)"
                        HandoffDiagnostics.emit("songid ERROR \(code)")
                        await report(nil)
                        return .failed
                    case .noMatch:
                        if current != nil, ProcessInfo.processInfo.systemUptime - lastHeard > linger {
                            current = nil
                        }
                    }
                }
                return .ended
            }
            group.addTask {
                var expectedTime: Double?
                var pacer = SongAudioPacer()
                for await chunk in stream {
                    if Task.isCancelled { break }
                    guard chunk.sourceTime.isFinite, chunk.buffer.format.sampleRate > 0 else {
                        HandoffDiagnostics.emit("songid INVALID_AUDIO")
                        return .failed
                    }
                    if let expectedTime,
                       chunk.discontinuity || abs(chunk.sourceTime - expectedTime) > 0.25 {
                        HandoffDiagnostics.emit("songid DISCONTINUITY")
                        return .discontinuity
                    }
                    expectedTime = chunk.sourceTime
                        + Double(chunk.buffer.frameLength) / chunk.buffer.format.sampleRate
                    if let playbackTime, let end = expectedTime {
                        do {
                            guard try await pacer.wait(until: end, playbackTime: playbackTime) else {
                                HandoffDiagnostics.emit("songid INVALID_PLAYHEAD")
                                return .failed
                            }
                        } catch is CancellationError { return .ended }
                        catch {
                            HandoffDiagnostics.emit("songid PACING_FAILED")
                            return .failed
                        }
                    }
                    guard !OfflineMode.shared.isEnabled else { return .ended }
                    session.matchStreamingBuffer(chunk.buffer, at: nil)
                    didFeed?(chunk, playbackTime == nil ? nil : pacer.playhead)
                }
                return .ended
            }
            let reason = await group.next() ?? .ended
            group.cancelAll()
            return reason
        }
        return reason
    }

    static let errorRest: TimeInterval = 30

    static func isSong(title: String, genres: [String]) -> Bool { // l10n:content - Shazam-provided metadata.
        guard !genres.isEmpty else { return false }
        if genres.contains(where: { $0.localizedCaseInsensitiveContains("sound effect") }) { return false }
        let title = title.lowercased()
        return !["sounds of ", "sound effect", "ambience", "white noise", "rain sounds"]
            .contains { title.contains($0) }
    }
}

struct SongConfirmation {
    static let window: TimeInterval = 45
    static let tolerance: TimeInterval = 4

    private var sightings: [String: (offset: TimeInterval, at: TimeInterval)] = [:]

    mutating func confirms(key: String, offset: TimeInterval, at now: TimeInterval) -> Bool {
        let seen = sightings[key]
        sightings[key] = (offset, now)
        sightings = sightings.filter { now - $0.value.at < Self.window }
        guard let seen, now - seen.at < Self.window,
              abs((offset - seen.offset) - (now - seen.at)) < Self.tolerance else { return false }
        sightings = [:]
        return true
    }

}
