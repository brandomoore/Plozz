import CoreModels
import Foundation
import Observation

@MainActor
@Observable
public final class EmbyConnectModel {
    public struct Choice: Identifiable {
        public let id, name: String
        public let address: URL?
    }

    public enum Phase {
        case loading, waiting(String), servers([Choice]), failed(LocalizedStringResource)
    }

    public private(set) var phase: Phase = .loading
    private let service: EmbyConnectService
    private let existingAccount: Account?
    private let onAuthenticated: (UserSession) throws -> Void
    private var servers: [EmbyConnectService.Server] = []
    private var task: Task<Void, Never>?

    public init(service: EmbyConnectService, existingAccount: Account? = nil,
                onAuthenticated: @escaping (UserSession) throws -> Void) {
        self.service = service
        self.existingAccount = existingAccount
        self.onAuthenticated = onAuthenticated
    }

    public func start() {
        cancel()
        phase = .loading
        task = Task {
            do {
                let pin = try await service.begin()
                try Task.checkCancellation()
                phase = .waiting(pin.Pin)
                let clock = ContinuousClock()
                let deadline = clock.now.advanced(by: .seconds(600))
                while clock.now < deadline {
                    try await Task.sleep(for: .seconds(3))
                    if let linked = try await service.linkedServers(ifApproved: pin) {
                        try Task.checkCancellation()
                        if let existingAccount {
                            guard let match = linked.first(where: { $0.id == existingAccount.server.id }) else {
                                throw AppError.conflict
                            }
                            try await finish(match)
                        } else {
                            servers = linked
                            showServers()
                        }
                        return
                    }
                }
                throw AppError.quickConnectExpired
            } catch { fail(error) }
        }
    }

    public func select(_ id: String) {
        guard case .servers = phase, let server = servers.first(where: { $0.id == id }) else { return }
        phase = .loading
        task = Task {
            do { try await finish(server) }
            catch { fail(error) }
        }
    }

    public func retry() {
        if servers.isEmpty { start() } else { showServers() }
    }

    public func cancel() {
        task?.cancel()
        task = nil
        servers = []
    }

    private func showServers() {
        phase = .servers(servers.map { Choice(id: $0.id, name: $0.name, address: $0.addresses.first) })
    }

    private func finish(_ server: EmbyConnectService.Server) async throws {
        phase = .loading
        let session = try await service.signIn(to: server)
        try Task.checkCancellation()
        if let existingAccount, session.userID != existingAccount.userID { throw AppError.conflict }
        try onAuthenticated(session)
    }

    private func fail(_ error: Error) {
        guard !Task.isCancelled else { return }
        if error as? AppError == .quickConnectExpired {
            phase = .failed("Request a new Emby Connect code to continue.")
        } else if error is EmbyConnectService.Failure {
            phase = .failed("This server needs a local network address or a secure remote address.")
        } else {
            phase = .failed((error as? AppError ?? .invalidResponse).userMessage)
        }
    }
}
