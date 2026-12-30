import CoreModels
import CryptoKit
import Foundation
import Observation

public struct LiveTVServerEnrollmentStatus: Identifiable, Equatable, Sendable {
    public let choice: LiveTVServerChoice
    public var id: String { choice.id }
    public internal(set) var phase: LiveTVImportPhase = .idle
    public internal(set) var availability: ServerLiveTVAvailability?
    public internal(set) var failure: LiveTVServerImportError?
    public internal(set) var sourceID: String?
}

@MainActor
@Observable
public final class LiveTVServerEnrollmentCoordinator {
    public private(set) var statuses: [LiveTVServerEnrollmentStatus] = []
    @ObservationIgnored private var generation = 0

    public init() {}

    public func invalidate() {
        generation &+= 1
        statuses = []
    }

    @discardableResult
    public func refresh(
        choices: [LiveTVServerChoice],
        resolver: @escaping LiveTVServerProviderResolver,
        store: any LiveTVSourcesStoring,
        suppressedAccountIDs: @MainActor () throws -> Set<String>,
        isAuthorized: @MainActor () -> Bool,
        diagnosticProfileID: String? = nil
    ) async -> [String] {
        guard isAuthorized() else { invalidate(); return [] }
        return await refresh(
            choices: choices, resolver: resolver, configuration: { try store.load() },
            suppressedAccountIDs: suppressedAccountIDs,
            apply: { updated in
                guard isAuthorized() else { throw CommitError.authorizationChanged }
                let current = try store.load()
                let suppressed = try suppressedAccountIDs()
                guard updated.playlists == current.playlists,
                      current.servers.allSatisfy({ updated.servers.contains($0) }),
                      updated.servers.allSatisfy({ source in
                          current.servers.contains(source) || !suppressed.contains(source.accountID)
                      }) else { throw CommitError.configurationChanged }
                try updated.validate()
                try store.save(updated)
            },
            diagnosticProfileID: diagnosticProfileID
        )
    }

    private enum CommitError: Error {
        case authorizationChanged, configurationChanged
    }

    @discardableResult
    public func refresh(
        choices: [LiveTVServerChoice],
        resolver: @escaping LiveTVServerProviderResolver,
        configuration: @MainActor () throws -> LiveTVSourcesConfiguration,
        suppressedAccountIDs: @MainActor () throws -> Set<String>,
        apply: @MainActor (LiveTVSourcesConfiguration) throws -> Void,
        diagnosticProfileID: String? = nil
    ) async -> [String] {
        generation &+= 1
        let request = generation
        var diagnosticIDs: [LiveTVSourceDiagnostics.Identity: String] = [.request: UUID().uuidString]
        diagnosticIDs[.profile] = diagnosticProfileID
        LiveTVSourceDiagnostics.shared.record(
            .enrollmentStarted, identities: diagnosticIDs, counts: [.choices: choices.count, .generation: request]
        )
        func decision(
            _ account: String, _ reason: LiveTVSourceDiagnostics.Reason, error: (any Error)? = nil,
            channels: Int = 0
        ) {
            LiveTVSourceDiagnostics.shared.record(
                .enrollmentDecision, identities: diagnosticIDs.merging([.account: account]) { _, new in new },
                counts: [.channels: channels], reason: reason, error: error
            )
        }
        var seen: Set<String> = []
        let choices = choices.filter {
            [.plex, .jellyfin, .emby, .iptv].contains($0.kind) && seen.insert($0.id).inserted
        }
        statuses = choices.map { LiveTVServerEnrollmentStatus(choice: $0) }
        var added: [String] = []
        defer {
            LiveTVSourceDiagnostics.shared.record(
                .enrollmentFinished, identities: diagnosticIDs, counts: [.added: added.count],
                flags: [.cancelled: Task.isCancelled, .current: request == generation]
            )
        }
        for choice in choices {
            guard request == generation, !Task.isCancelled else { return added }
            let currentConfiguration: LiveTVSourcesConfiguration
            let suppressed: Set<String>
            do {
                currentConfiguration = try configuration()
                suppressed = try suppressedAccountIDs()
            }
            catch {
                decision(choice.id, .storage, error: error)
                update(choice.id) { $0.phase = .failed; $0.failure = .configurationNotSaved }
                continue
            }
            guard !suppressed.contains(choice.id) else { decision(choice.id, .suppressed); continue }
            let existing = currentConfiguration.servers.first { $0.accountID == choice.id }
            if let existing, !existing.isEnabled { decision(choice.id, .disabled); continue }
            guard let context = resolver(choice.id), context.accountID == choice.id,
                  context.kind == choice.kind, !context.authorizationID.isEmpty else {
                decision(choice.id, .accountUnavailable)
                update(choice.id) { $0.phase = .failed; $0.failure = .accountUnavailable }
                continue
            }
            update(choice.id) { $0.phase = .loading; $0.sourceID = existing?.id }
            do {
                let availability = try await context.provider.liveTVAvailability()
                try Task.checkCancellation()
                guard request == generation else { return added }
                guard let current = resolver(choice.id), current.accountID == context.accountID,
                      current.kind == context.kind,
                      current.authorizationID == context.authorizationID else {
                    decision(choice.id, .authorizationChanged)
                    update(choice.id) { $0.phase = .failed; $0.failure = .accountUnavailable }
                    continue
                }
                update(choice.id) {
                    $0.phase = .loaded
                    $0.availability = availability
                }
                let hasPlayableCatalog = availability.hasChannels
                    && (availability.status == .available || availability.status == .unsupportedPlaybackMode)
                let waitingForIPTVChannels = choice.kind == .iptv && availability.status == .noChannels
                guard hasPlayableCatalog || waitingForIPTVChannels else {
                    decision(choice.id, .unavailable, channels: availability.channelCount)
                    continue
                }
                var latest: LiveTVSourcesConfiguration
                let currentSuppression: Set<String>
                do {
                    latest = try configuration()
                    currentSuppression = try suppressedAccountIDs()
                }
                catch {
                    decision(choice.id, .storage, error: error)
                    update(choice.id) { $0.phase = .failed; $0.failure = .configurationNotSaved }
                    continue
                }
                guard !currentSuppression.contains(choice.id) else { decision(choice.id, .suppressed); continue }
                if let existing = latest.servers.first(where: { $0.accountID == choice.id }) {
                    update(choice.id) { $0.sourceID = existing.id }
                    decision(choice.id, .alreadyConfigured, channels: availability.channelCount)
                    continue
                }
                let source = LiveTVServerSource(
                    id: Self.sourceID(accountID: choice.id),
                    name: choice.name, accountID: choice.id
                )
                latest.servers.append(source)
                do {
                    try latest.validate()
                    try apply(latest)
                } catch {
                    decision(choice.id, .storage, error: error)
                    update(choice.id) {
                        $0.phase = .failed
                        $0.failure = .configurationNotSaved
                    }
                    continue
                }
                added.append(source.id)
                decision(choice.id, .saved, channels: availability.channelCount)
                update(choice.id) { $0.sourceID = source.id }
            } catch {
                guard request == generation else { return added }
                if Task.isCancelled || error is CancellationError
                    || (error as? AppError) == .cancelled || (error as? URLError)?.code == .cancelled {
                    decision(choice.id, .cancelled)
                    update(choice.id) { $0.phase = .idle }
                    return added
                }
                update(choice.id) {
                    $0.phase = .failed
                    $0.failure = LiveTVServerImportError.sanitized(error, fallback: .serviceUnavailable)
                }
                LiveTVSourceDiagnostics.shared.record(
                    .enrollmentDecision,
                    identities: diagnosticIDs.merging([.account: choice.id]) { _, new in new },
                    flags: [.failed: true], error: error
                )
            }
        }
        return added
    }

    public static func sourceID(accountID: String) -> String {
        let hash = SHA256.hash(data: Data(accountID.utf8)).map { String(format: "%02x", $0) }.joined()
        return "server-\(hash)"
    }

    private func update(_ accountID: String, _ change: (inout LiveTVServerEnrollmentStatus) -> Void) {
        guard let index = statuses.firstIndex(where: { $0.id == accountID }) else { return }
        change(&statuses[index])
    }
}
