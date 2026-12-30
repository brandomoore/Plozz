import Foundation
import Observation
import CoreModels
import ProviderPlex

@MainActor
@Observable
public final class PlexAuthViewModel {
    public enum Phase: Equatable {
        case idle
        case requesting
        case awaitingLink(code: String, authorizationURL: URL, expiresAt: Date)
        case loadingServers
        case selectingServer([PlexServerCandidate])
        case error(LocalizedStringResource)
    }

    public private(set) var phase: Phase = .idle

    public var codeLifetime: TimeInterval { service.timeout }

    private let service: PlexAuthService
    private let onAuthenticated: (UserSession) throws -> Void
    private let onAuthenticatedMany: ([UserSession]) throws -> Void
    private let reconnectingAccount: Account?
    private var flow: Task<Void, Never>?
    private var authToken: String?

    public init(
        service: PlexAuthService,
        reconnectingAccount: Account? = nil,
        onAuthenticated: @escaping (UserSession) throws -> Void,
        onAuthenticatedMany: @escaping ([UserSession]) throws -> Void = { _ in }
    ) {
        self.service = service
        self.reconnectingAccount = reconnectingAccount
        self.onAuthenticated = onAuthenticated
        self.onAuthenticatedMany = onAuthenticatedMany
    }

    public func start() {
        flow?.cancel()
        phase = .requesting
        flow = Task { [weak self] in
            guard let self else { return }
            do {
                while true {
                    try Task.checkCancellation()
                    async let manualPinRequest = service.begin()
                    async let hostedPinRequest = service.begin(strong: true)
                    let (manualPin, hostedPin) = try await (manualPinRequest, hostedPinRequest)
                    try Task.checkCancellation()
                    let expiresAt = Date().addingTimeInterval(service.timeout)
                    self.phase = .awaitingLink(
                        code: manualPin.code,
                        authorizationURL: service.authorizationURL(for: hostedPin),
                        expiresAt: expiresAt
                    )

                    switch try await Self.awaitLinkOrExpiry(
                        service: service,
                        pins: [manualPin, hostedPin],
                        expiresAt: expiresAt
                    ) {
                    case let .linked(token):
                        try Task.checkCancellation()
                        self.authToken = token
                        self.phase = .loadingServers

                        let servers = try await service.servers(authToken: token)
                        try Task.checkCancellation()
                        if let account = self.reconnectingAccount {
                            guard let server = servers.first(where: { $0.id == account.server.id }) else {
                                self.phase = .error("This Plex account no longer has access to the saved server. Sign in with the original account or restore its server access in Plex.")
                                return
                            }
                            try await self.finish(with: server, token: token)
                            return
                        }
                        switch servers.count {
                        case 0:
                            self.phase = .error("No Plex servers are available on this account.")
                        default:
                            self.phase = .selectingServer(servers)
                        }
                        return
                    case .expired:
                        continue // Transparently issue a fresh code + QR.
                    }
                }

            } catch is CancellationError {
            } catch let error as PlexPinError {
                guard !Task.isCancelled else { return }
                self.phase = .error(error.userMessage)
            } catch let error as AppError {
                guard !Task.isCancelled else { return }
                if error == .cancelled { return }
                if error == .conflict { HandoffDiagnostics.emit("plex.onboarding conflict=linkFlow") }
                self.phase = .error(error.userMessage)
            } catch {
                guard !Task.isCancelled else { return }
                self.phase = .error(AppError.unknown("").userMessage)
            }
        }
    }

    public func startIfNeeded() {
        guard flow == nil else { return }
        start()
    }

    enum LinkOutcome: Equatable, Sendable {
        case linked(String)
        case expired
    }

    nonisolated static func awaitLinkOrExpiry(
        service: PlexAuthService,
        pins: [PlexPinChallenge],
        expiresAt: Date
    ) async throws -> LinkOutcome {
        try await withThrowingTaskGroup(of: LinkOutcome.self) { group in
            for (index, pin) in pins.enumerated() {
                group.addTask {
                    do {
                        let initialDelay = index == 0 ? 0 : service.pollInterval / 2
                        return .linked(try await service.awaitLink(
                            for: pin,
                            initialDelay: initialDelay
                        ))
                    } catch let error as AppError where error == .quickConnectExpired {
                        return .expired
                    }
                }
            }
            group.addTask {
                let remaining = expiresAt.timeIntervalSinceNow
                if remaining > 0 {
                    try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                }
                return .expired
            }
            let outcome = try await group.next()!
            group.cancelAll()
            return outcome
        }
    }

    public func selectServer(_ candidate: PlexServerCandidate) {
        selectServers([candidate])
    }

    public func selectServers(_ candidates: [PlexServerCandidate]) {
        guard reconnectingAccount == nil,
              let token = authToken, !candidates.isEmpty else { return }
        flow?.cancel()
        phase = .loadingServers
        flow = Task { [weak self] in
            guard let self else { return }
            do {
                var sessions: [UserSession] = []
                for candidate in candidates {
                    try Task.checkCancellation()
                    sessions.append(try await self.service.makeSession(for: candidate, authToken: token))
                }
                try Task.checkCancellation()
                if sessions.count == 1 {
                    try self.onAuthenticated(sessions[0])
                } else {
                    try self.onAuthenticatedMany(sessions)
                }
            } catch is CancellationError {
            } catch let error as AppError {
                if error == .conflict { HandoffDiagnostics.emit("plex.onboarding conflict=serverSelection") }
                self.phase = .error(error.userMessage)
            } catch {
                self.phase = .error(AppError.unknown("").userMessage)
            }
        }
    }

    private func finish(with candidate: PlexServerCandidate, token: String) async throws {
        let session = try await service.makeSession(for: candidate, authToken: token)
        try Task.checkCancellation()
        if let account = reconnectingAccount, session.userID != account.userID {
            phase = .error("Sign in with the original Plex account to reconnect this server.")
            return
        }
        try onAuthenticated(session)
    }

    public func cancel() {
        flow?.cancel()
        flow = nil
        authToken = nil
    }

    public func retry() {
        start()
    }
}
