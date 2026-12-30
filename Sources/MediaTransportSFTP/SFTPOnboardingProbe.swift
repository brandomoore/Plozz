import Foundation
import MediaTransportCore

public enum SFTPOnboardingProbeResult: Sendable, Equatable {
    case success(hostKeySHA256: Data)
    case unreachable
    case authenticationFailed
    case failed(String)
    case cancelled
}

public struct SFTPDirectoryItem: Sendable, Equatable {
    public let name: String
    public let path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

public enum SFTPDirectoryListing: Sendable, Equatable {
    case success([SFTPDirectoryItem])
    case authenticationFailed
    case unreachable
    case failed(String)
    case cancelled
}

/// SSH presents its host key before user authentication. Use a non-secret probe until the user
/// approves the fingerprint, then authenticate on a pinned connection.
public protocol SFTPOnboardingProbing: Sendable {
    func captureHostKey(
        host: String,
        port: Int
    ) async -> SFTPOnboardingProbeResult

    func listDirectories(
        host: String,
        port: Int,
        username: String,
        password: String,
        hostKeySHA256: Data,
        path: String
    ) async -> SFTPDirectoryListing
}

public struct SFTPOnboardingProbe: SFTPOnboardingProbing {
    public init() {}

    public func captureHostKey(
        host: String,
        port: Int
    ) async -> SFTPOnboardingProbeResult {
        let backend = NIOSSHSFTPBackend()
        defer { Task { await backend.shutdown() } }
        do {
            try await backend.connect(
                host: host,
                port: port,
                credential: .password(
                    username: "plozz-host-key-probe",
                    password: ""
                ),
                hostKeyPolicy: .captureTrustOnFirstUse
            )
        } catch {
            if let fingerprint = backend.capturedHostKeyFingerprint,
               fingerprint.count == 32 {
                return .success(hostKeySHA256: Data(fingerprint))
            }
            return Self.classify(error)
        }
        guard let fingerprint = backend.capturedHostKeyFingerprint, fingerprint.count == 32 else {
            return .failed("Couldn’t read this server’s host key.")
        }
        return .success(hostKeySHA256: Data(fingerprint))
    }

    public func listDirectories(
        host: String,
        port: Int,
        username: String,
        password: String,
        hostKeySHA256: Data,
        path: String
    ) async -> SFTPDirectoryListing {
        let backend = NIOSSHSFTPBackend()
        defer { Task { await backend.shutdown() } }
        do {
            try await backend.connect(
                host: host,
                port: port,
                credential: .password(username: username, password: password),
                hostKeyPolicy: .pinned(sha256: Array(hostKeySHA256))
            )
            let entries = try await backend.list(path: path)
            let base = path == "/" ? "" : (path.hasSuffix("/") ? String(path.dropLast()) : path)
            let items = entries
                .filter { $0.kind == .directory && $0.name != "." && $0.name != ".." }
                .map { SFTPDirectoryItem(name: $0.name, path: "\(base)/\($0.name)") }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return .success(items)
        } catch {
            switch Self.classify(error) {
            case .authenticationFailed: return .authenticationFailed
            case .unreachable: return .unreachable
            case .cancelled: return .cancelled
            case .failed(let reason): return .failed(reason)
            case .success: return .failed("Couldn’t list this folder.")
            }
        }
    }

    private static func classify(_ error: Error) -> SFTPOnboardingProbeResult {
        guard let transportError = error as? MediaTransportError else {
            return .failed("Couldn’t connect to this server.")
        }
        switch transportError {
        case .authentication, .permissionDenied:
            return .authenticationFailed
        case .cancelled:
            return .cancelled
        case .transport, .timeout, .resourceBusy:
            return .unreachable
        case .trust(let reason),
             .protocolViolation(let reason),
             .invalidInput(let reason),
             .unsupportedRange(let reason),
             .sourceChanged(let reason):
            return .failed(reason)
        case .unsupportedCapability(let reason):
            return .failed(reason)
        }
    }
}
