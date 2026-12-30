import Foundation
import CoreModels
import ProviderShare

public enum MediaShareAuthMode: Equatable, Sendable {
    case usernamePassword
    case token
}

public enum MediaShareTrustKind: Equatable, Sendable {
    case none
    case tlsLeafOnUntrusted
    case sshHostKeyRequired
}

public enum PlaintextCredentialRisk: Equatable, Sendable {
    case never
    case whenInsecureScheme
    case always
}

public struct TransportOnboardingDescriptor: Sendable {
    public let kind: MediaShareTransportKind

    // MARK: Discovery
    public let bonjourServiceTypes: [String]
    /// An open TCP port alone does not identify a transport. Each sweep target needs
    /// protocol-specific evidence.
    public let sweepTargets: [TransportSweepTarget]
    public let defaultPort: Int

    // MARK: Authenticate
    public let authModes: [MediaShareAuthMode]
    public let allowsBlankGuest: Bool
    public let plaintextCredentialRisk: PlaintextCredentialRisk

    // MARK: Approve trust
    public let trust: MediaShareTrustKind

    // MARK: Presentation
    public let listsSharesNotFolders: Bool

    public let isImplemented: Bool
}

public enum MediaShareTransportCatalog {
    public static let all: [TransportOnboardingDescriptor] = [
        TransportOnboardingDescriptor(
            kind: .smb,
            bonjourServiceTypes: ["_smb._tcp"],
            sweepTargets: [],
            defaultPort: 445,
            authModes: [.usernamePassword],
            allowsBlankGuest: true,
            plaintextCredentialRisk: .never,
            trust: .none,
            listsSharesNotFolders: true,
            isImplemented: true
        ),
        TransportOnboardingDescriptor(
            kind: .webDAV,
            bonjourServiceTypes: ["_webdav._tcp", "_webdavs._tcp"],
            sweepTargets: [
                TransportSweepTarget(port: 80, probe: .webDAVHTTP),
                TransportSweepTarget(port: 443, probe: .webDAVHTTPS),
                TransportSweepTarget(port: 5005, probe: .webDAVHTTP),
                TransportSweepTarget(port: 5006, probe: .webDAVHTTPS),
                TransportSweepTarget(port: 8080, probe: .webDAVHTTP),
                TransportSweepTarget(port: 8443, probe: .webDAVHTTPS),
                TransportSweepTarget(port: 8000, probe: .webDAVHTTP),
                TransportSweepTarget(port: 8888, probe: .webDAVHTTP),
                TransportSweepTarget(port: 8384, probe: .webDAVHTTP),
            ],
            defaultPort: 443,
            authModes: [.usernamePassword, .token],
            allowsBlankGuest: true,
            plaintextCredentialRisk: .whenInsecureScheme,
            trust: .tlsLeafOnUntrusted,
            listsSharesNotFolders: false,
            isImplemented: true
        ),
        TransportOnboardingDescriptor(
            kind: .nfs,
            bonjourServiceTypes: ["_nfs._tcp"],
            sweepTargets: [],
            defaultPort: 2049,
            authModes: [],
            allowsBlankGuest: false,
            plaintextCredentialRisk: .never,
            trust: .none,
            listsSharesNotFolders: false,
            isImplemented: true
        ),
        TransportOnboardingDescriptor(
            kind: .sftp,
            bonjourServiceTypes: ["_sftp-ssh._tcp"],
            sweepTargets: [
                TransportSweepTarget(port: 22, probe: .sshBanner),
            ],
            defaultPort: 22,
            authModes: [.usernamePassword],
            allowsBlankGuest: false,
            plaintextCredentialRisk: .never,
            trust: .sshHostKeyRequired,
            listsSharesNotFolders: false,
            isImplemented: true
        ),
        TransportOnboardingDescriptor(
            kind: .ftp,
            bonjourServiceTypes: ["_ftp._tcp"],
            // Implicit FTPS on port 990 wraps its greeting in TLS, so a plain FTP
            // banner probe cannot detect it.
            sweepTargets: [
                TransportSweepTarget(port: 21, probe: .ftpBanner),
            ],
            defaultPort: 21,
            authModes: [.usernamePassword],
            allowsBlankGuest: true,
            plaintextCredentialRisk: .always,
            trust: .tlsLeafOnUntrusted,
            listsSharesNotFolders: false,
            isImplemented: true
        ),
    ]

    public static func descriptor(for kind: MediaShareTransportKind) -> TransportOnboardingDescriptor? {
        all.first { $0.kind == kind }
    }

    public static let preferenceOrder: [MediaShareTransportKind] = [.smb, .nfs, .webDAV, .sftp, .ftp]

    public static func preferredKind(among kinds: [MediaShareTransportKind]) -> MediaShareTransportKind? {
        preferenceOrder.first { kinds.contains($0) } ?? kinds.first
    }
}
