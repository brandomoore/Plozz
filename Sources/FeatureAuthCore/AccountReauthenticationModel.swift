import CoreModels
import CoreNetworking
import Foundation
import Observation
import ProviderSilo

@MainActor
@Observable
public final class AccountReauthenticationModel {
    public let account: Account
    public let deviceID: String
    public private(set) var errorMessage: LocalizedStringResource?
    private let store: AccountPersisting
    private let isAuthorized: () -> Bool
    private let onAuthenticated: () -> Void
    private let onComplete: () -> Void
    private var isActive = true
    private var profileVerifier: (() throws -> any ServerProfilePINVerifying)?
    public var needsProfilePIN: Bool { profileVerifier != nil }
    public private(set) var checkingPIN = false
    public private(set) var pinError: LocalizedStringResource?
    private var pinTask: Task<Void, Never>?
    public private(set) var embyRequiresNewCode = false
    public private(set) var checkedEmbyGrant = false

    public init(
        account: Account, deviceID: String, store: AccountPersisting,
        isAuthorized: @escaping () -> Bool,
        profileVerifier: (() throws -> any ServerProfilePINVerifying)? = nil,
        onAuthenticated: @escaping () -> Void = {},
        onComplete: @escaping () -> Void
    ) {
        self.account = account
        self.deviceID = deviceID
        self.store = store
        self.isAuthorized = isAuthorized
        self.profileVerifier = profileVerifier
        self.onAuthenticated = onAuthenticated
        self.onComplete = onComplete
    }

    public func recoverEmbyIfLinked(service: EmbyConnectService) async {
        guard account.server.provider == .emby, !checkedEmbyGrant else { return }
        do {
            guard isActive, isAuthorized(), !Task.isCancelled else { throw AppError.cancelled }
            guard let grant = try store.embyConnectGrant(for: account) else {
                checkedEmbyGrant = true
                return
            }
            let session = try await service.reconnect(grant, account: account)
            try complete(session)
        } catch {
            guard isActive, !Task.isCancelled, errorMessage == nil else { return }
            if error as? AppError == .invalidCredentials {
                embyRequiresNewCode = true
                checkedEmbyGrant = true
            }
            errorMessage = (error as? AppError ?? .invalidResponse).userMessage
        }
    }

    @discardableResult
    public func submitProfilePIN(_ pin: String) -> Task<Void, Never>? {
        guard isActive, !checkingPIN, !pin.isEmpty, let profileVerifier else { return nil }
        checkingPIN = true
        pinError = nil
        pinTask = Task {
            defer { checkingPIN = false; pinTask = nil }
            do {
                guard isAuthorized() else { throw AppError.conflict }
                let verifier = try profileVerifier()
                let commit = try await verifier.verifyProfilePIN(pin)
                try Task.checkCancellation()
                guard isActive, isAuthorized() else { throw AppError.conflict }
                try commit()
                isActive = false
                onComplete()
            } catch {
                guard isActive, !Task.isCancelled else { return }
                if !isAuthorized() || error as? AppError == .conflict {
                    pinError = "This connection changed. Close sign-in and try again."
                } else if error as? AppError == .unauthorized || (error as? SiloSetupFailure)?.diagnostic.httpStatus == 401 {
                    self.profileVerifier = nil
                    errorMessage = AppError.unauthorized.userMessage
                } else if let failure = error as? SiloSetupFailure, failure.underlying == .unauthorized {
                    pinError = "We couldn't verify your Silo profile PIN. Try again."
                } else if let failure = error as? SiloSetupFailure {
                    pinError = failure.userMessage
                } else if case SiloAuthenticationError.incorrectPIN = error {
                    pinError = "That profile PIN did not match. Try again."
                } else {
                    pinError = (error as? AppError)?.userMessage ?? "We couldn't verify your Silo profile PIN. Try again."
                }
            }
        }
        return pinTask
    }

    public func complete(_ session: UserSession) throws {
        guard isActive, isAuthorized(), !Task.isCancelled else {
            PlozzLog.auth.info("Account recovery authorization changed")
            errorMessage = "This connection changed. Close sign-in and try again."
            throw AppError.cancelled
        }
        guard session.server.provider == account.server.provider,
              session.server.id == account.server.id, session.userID == account.userID else {
            PlozzLog.auth.info("Account recovery rejected a different server or user")
            errorMessage = "Sign in with the same account and server profile to restore this connection."
            throw AppError.conflict
        }
        do {
            try store.replaceAuthenticatedSession(session, expected: account)
        } catch {
            PlozzLog.auth.error("Unable to persist recovered server account")
            if error as? AppError == .conflict {
                errorMessage = "This connection changed. Close sign-in and try again."
            } else {
                errorMessage = "Couldn’t save the sign-in. Your existing connection has not been removed. Try again."
            }
            throw error
        }
        isActive = false
        onAuthenticated()
        onComplete()
    }

    public func retry() { errorMessage = nil }
    public func cancel() {
        isActive = false
        pinTask?.cancel()
    }
}
