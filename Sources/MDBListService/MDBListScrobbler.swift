import CoreModels
import CoreNetworking
import Foundation

struct MDBListScrobbleBody: Encodable, Sendable {
    struct Title: Encodable, Sendable {
        let ids: MDBListTrackingIDs
        var season: Int?
        var episode: Int?
    }
    var movie: Title?
    var show: Title?
    let progress: Double
    let app_name = "Plozz"

    init(_ target: MDBListHistoryExportTarget, progress: Double) {
        self.progress = progress
        let title = Title(ids: target.ids, season: target.season, episode: target.number)
        if target.season == nil { movie = title } else { show = title }
    }
}

extension MDBListClient {
    func sendScrobble(_ action: String, target: MDBListHistoryExportTarget, percent: Double) async throws {
        struct Response: Decodable, Sendable { let action: String }
        // At 90% or above, even a start or pause can record a play. Only the outbox should
        // submit completions.
        guard percent.isFinite, (0..<90).contains(percent) else { throw AppError.invalidResponse }
        let response: Response = try await post(
            "/scrobble/\(action)", query: [.init(name: "min_progress", value: "90")],
            body: MDBListScrobbleBody(target, progress: percent)
        )
        guard !response.action.isEmpty else { throw AppError.invalidResponse }
    }
}

public actor MDBListScrobbler {
    typealias Resolver = @MainActor @Sendable (Int, Int, Int) async throws -> MediaItem?
    private let client: MDBListClient
    private let validate: @Sendable () async throws -> Void
    private let resolve: Resolver?
    private var lastReport: (target: MDBListHistoryExportTarget, progress: Double, date: Date)?
    private var verified: MDBListHistoryExportTarget?
    private var nextAttempt = Date.distantPast

    init(client: MDBListClient, resolve: Resolver?, validate: @escaping @Sendable () async throws -> Void) {
        self.client = client
        self.resolve = resolve
        self.validate = validate
    }

    public func scrobble(item: MediaItem, progress: Double, event: PlaybackEvent) async {
        guard event != .stop, Date() >= nextAttempt, progress.isFinite, (0..<90).contains(progress),
              let target = MDBListHistoryExportTarget(item: item) else { return }
        if event == .progress, let lastReport, lastReport.target == target,
           Date().timeIntervalSince(lastReport.date) < 120, abs(progress - lastReport.progress) < 5 { return }
        lastReport = (target, progress, Date())
        do {
            try await validate()
            if target != verified {
                guard try await target.canScrobble(resolve: resolve) else { return }
                verified = target
            }
            try await MDBListClient.$validateScope.withValue(validate) {
                try await client.sendScrobble(event == .pause ? "pause" : "start", target: target, percent: progress)
            }
        } catch AppError.rateLimited(let delay) {
            nextAttempt = Date().addingTimeInterval(max(1, delay ?? 300))
        } catch {
            PlozzLog.playback.debug("MDBList live reporting unavailable; playback continues")
        }
    }
}

extension MDBListHistoryExportTarget {
    func canScrobble(resolve: MDBListScrobbler.Resolver?) async throws -> Bool {
        if usesTMDbOrder { return true }
        guard let resolve, let parent = ids.tmdb, let season, let number,
              let item = try await resolve(parent, season, number),
              item.kind == .episode, item.seasonNumber == season, item.episodeNumber == number,
              item.providerID(.seriesTmdb) == String(parent), let episodeIDs else { return false }
        if let tmdb = episodeIDs.tmdb { return item.providerID(.tmdb) == String(tmdb) }
        if let tvdb = episodeIDs.tvdb { return item.providerID(.tvdb) == String(tvdb) }
        return false
    }
}

extension MDBListService {
    public func playbackScrobbler() -> MDBListScrobbler? {
        guard let admission = historyActivationID, let client else { return nil }
        return .init(client: client, resolve: resolveTrackingEpisode, validate: validation(for: admission))
    }

    func validation(for admission: String) -> @Sendable () async throws -> Void {
        let viewer = trackingViewerScope()
        let check: @MainActor @Sendable () throws -> Void = { [weak self] in
            try Task.checkCancellation()
            guard let self, self.historyActivationID == admission, self.trackingViewerScope() == viewer,
                  !OfflineMode.shared.isEnabled else { throw CancellationError() }
        }
        return { try await check() }
    }

    public func reportPlayback(_ delivery: TrackerPlaybackDelivery) async throws {
        guard delivery.trackerID == historySyncTrackerID, permitsTracking(),
              delivery.serverScope.profileID == (namespace ?? ProfileStore.defaultProfileID),
              let client else { throw WatchMutationServerScopeError.unavailable }
        guard historyActivationID == delivery.connectionID else { throw TrackerPlaybackDeliveryError.connectionChanged }
        let sample = delivery.sample
        try sample.validate()
        guard sample.isPersonalVideo != true, let target = MDBListHistoryExportTarget(
            kind: sample.kind, providers: sample.providerIDs, season: sample.season,
            number: sample.episode, end: sample.episodeEnd, ordering: sample.ordering
        ) else { throw TrackerPlaybackDeliveryError.unsupportedIdentity }
        do {
            try await MDBListClient.$validateScope.withValue(validation(for: delivery.connectionID)) {
                if let completedAt = delivery.completedAt {
                    try await client.setWatched(true, target: target, at: completedAt)
                } else {
                    guard try await target.canScrobble(resolve: resolveTrackingEpisode) else {
                        throw TrackerPlaybackDeliveryError.unsupportedIdentity
                    }
                    if delivery.attempts > 0 || Date().timeIntervalSince(sample.capturedAt) > 120 {
                        let snapshot = try await historySnapshot(expectedConnectionID: delivery.connectionID)
                        guard !snapshot.observations.contains(where: { row in
                            guard target.matches(row) else { return false }
                            switch row.fact {
                            case let .watched(at), let .pausedPercentage(_, at), let .resumePercentage(_, at):
                                return at.map { $0 > sample.capturedAt } ?? true
                            default: return false
                            }
                        }) else { throw TrackerPlaybackDeliveryError.remoteConflict }
                    }
                    try await client.sendScrobble("stop", target: target, percent: sample.position / sample.duration * 100)
                }
            }
        } catch AppError.rateLimited(let delay) { throw TrackerPlaybackDeliveryError.retryAfter(delay) }
        catch AppError.notFound { throw TrackerPlaybackDeliveryError.unsupportedIdentity }
        catch AppError.accessRestricted { throw TrackerPlaybackDeliveryError.accessDenied }
    }
}
