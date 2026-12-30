import CoreModels
import Foundation
import MediaTransportCore

public enum FTPScheme: String, Sendable, CaseIterable {
    case ftp
    case ftps
}

public enum FTPSecurity: Sendable, Equatable {
    case plaintext
    case explicitTLS
    case implicitTLS

    var isImplicitTLS: Bool { self == .implicitTLS }
    var negotiatesExplicitTLS: Bool { self == .explicitTLS }
    var usesTLS: Bool { self != .plaintext }
}

public enum FTPCredential: Sendable, Equatable {
    case anonymous
    case password(username: String, password: String)

    var loginPair: (user: String, pass: String) {
        switch self {
        case .anonymous:
            return ("anonymous", "anonymous@plozz")
        case let .password(username, password):
            let user = username.isEmpty ? "anonymous" : username
            return (user, password)
        }
    }
}

public struct FTPMediaTransportConfiguration: Sendable, Equatable {
    public let credential: FTPCredential
    public let security: FTPSecurity
    public let trustPolicy: FTPTrustPolicy

    public init(
        credential: FTPCredential,
        security: FTPSecurity,
        trustPolicy: FTPTrustPolicy = .system
    ) {
        self.credential = credential
        self.security = security
        self.trustPolicy = trustPolicy
    }
}

public enum FTPTrustPolicy: Sendable, Equatable {
    case system
    case pinnedLeaf(sha256: [UInt8], revision: UUID)
}

/// The share browser retries raw vault errors. Map permanent credential failures to
/// `MediaTransportError.authentication`.
public typealias FTPMediaTransportConfigurationProvider =
    @Sendable (String, CredentialRevision) throws -> FTPMediaTransportConfiguration
