import Foundation
import Observation
import CoreModels

@MainActor
@Observable
public final class QuickConnectViewModel {
    public enum Phase: Equatable {
        case idle
        case requesting
        case awaitingApproval(code: String, expiresAt: Date)
        case success
        case error(LocalizedStringResource)
    }

    public private(set) var phase: Phase = .idle

    public var codeLifetime: TimeInterval { service.timeout }

    private let service: QuickConnectService
    private let onAuthenticated: (UserSession) throws -> Void
    private var flow: Task<Void, Never>?

    public init(
        service: QuickConnectService,
        onAuthenticated: @escaping (UserSession) throws -> Void
    ) {
        self.service = service
        self.onAuthenticated = onAuthenticated
    }

    public func start() {
        flow?.cancel()
        phase = .requesting
        flow = Task { [weak self] in
            guard let self else { return }
            do {
                while true {
                    try Task.checkCancellation()
                    let challenge = try await service.begin()
                    try Task.checkCancellation()
                    let expiresAt = Date().addingTimeInterval(service.timeout)
                    self.phase = .awaitingApproval(code: challenge.userCode, expiresAt: expiresAt)

                    switch try await Self.awaitApprovalOrExpiry(service: service, challenge: challenge, expiresAt: expiresAt) {
                    case let .approved(session):
                        try Task.checkCancellation()
                        try self.onAuthenticated(session)
                        self.phase = .success
                        return
                    case .expired:
                        continue // Transparently issue a fresh code.
                    }
                }
            } catch is CancellationError {
            } catch let error as AppError {
                if Task.isCancelled || error == .cancelled { return }
                self.phase = .error(error.userMessage)
            } catch {
                guard !Task.isCancelled else { return }
                self.phase = .error(AppError.unknown("").userMessage)
            }
        }
    }

    private enum ApprovalOutcome {
        case approved(UserSession)
        case expired
    }

    private static func awaitApprovalOrExpiry(
        service: QuickConnectService,
        challenge: QuickConnectChallenge,
        expiresAt: Date
    ) async throws -> ApprovalOutcome {
        try await withThrowingTaskGroup(of: ApprovalOutcome.self) { group in
            group.addTask {
                do {
                    return .approved(try await service.awaitApproval(for: challenge))
                } catch let error as AppError where error == .quickConnectExpired {
                    return .expired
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

    public func cancel() {
        flow?.cancel()
        flow = nil
    }

    public func retry() {
        start()
    }
}
