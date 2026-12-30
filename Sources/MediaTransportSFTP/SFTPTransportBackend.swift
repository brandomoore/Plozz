import Foundation
import MediaTransportCore

public enum SFTPMediaTransportCredential: Sendable, Equatable {
    case password(username: String, password: String)
    case privateKey(username: String, privateKeyPEM: String)

    var username: String {
        switch self {
        case let .password(username, _): return username
        case let .privateKey(username, _): return username
        }
    }
}

public enum SFTPHostKeyPolicy: Sendable, Equatable {
    case pinned(sha256: [UInt8])
    case captureTrustOnFirstUse
}

public struct SFTPMediaTransportConfiguration: Sendable, Equatable {
    public let credential: SFTPMediaTransportCredential
    public let hostKeyPolicy: SFTPHostKeyPolicy

    public init(credential: SFTPMediaTransportCredential, hostKeyPolicy: SFTPHostKeyPolicy) {
        self.credential = credential
        self.hostKeyPolicy = hostKeyPolicy
    }
}

struct SFTPBackendEntry: Sendable, Equatable {
    let name: String
    let kind: RemoteFileEntryKind
    let size: Int64?
    let modifiedAt: Date?

    init(name: String, kind: RemoteFileEntryKind, size: Int64?, modifiedAt: Date?) {
        self.name = name
        self.kind = kind
        self.size = size
        self.modifiedAt = modifiedAt
    }
}

struct SFTPFileHandle: Sendable, Equatable {
    let rawValue: [UInt8]
}

protocol SFTPTransportBackend: Sendable {
    func connect(
        host: String,
        port: Int,
        credential: SFTPMediaTransportCredential,
        hostKeyPolicy: SFTPHostKeyPolicy
    ) async throws

    func realPath(_ path: String) async throws -> String

    func list(path: String) async throws -> [SFTPBackendEntry]
    func stat(path: String) async throws -> SFTPBackendEntry
    func readSmallFile(path: String, maximumBytes: Int) async throws -> Data

    func openFile(path: String) async throws -> (handle: SFTPFileHandle, entry: SFTPBackendEntry)

    func fstat(handle: SFTPFileHandle) async throws -> SFTPBackendEntry

    func read(handle: SFTPFileHandle, offset: Int64, length: Int) async throws -> Data

    func closeFile(handle: SFTPFileHandle) async

    func shutdown() async

    var capturedHostKeyFingerprint: [UInt8]? { get }
}
