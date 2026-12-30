import Foundation

public protocol RotatingCredentialStoring: Sendable {
    func credential(accountID: String, revision: CredentialRevision) throws -> String
    func rotateCredential(
        accountID: String, revision: CredentialRevision, expected: String, replacement: String
    ) throws
}

public protocol ServerProfilePINVerifying: Sendable {
    func verifyProfilePIN(_ pin: String) async throws -> @Sendable () throws -> Void
}

public protocol ProviderHTTPResourceResolving: Sendable {
    func resolveHTTPResource(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL
}
