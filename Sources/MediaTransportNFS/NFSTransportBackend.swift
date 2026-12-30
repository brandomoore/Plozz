import CoreModels
import Foundation
import MediaTransportCore
import TransportNFS

struct NFSBackendEntry: Sendable, Equatable {
    let name: String
    let kind: RemoteFileEntryKind
    let size: Int64?
    let modifiedAt: Date?
    var changeToken: String? = nil
}

protocol NFSTransportBackend: Sendable {
    func connect(host: String, exportPath: String, nfsPort: UInt16?) async throws
    func validate() async throws
    func list(relativePath: String) async throws -> [NFSBackendEntry]
    func stat(relativePath: String) async throws -> NFSBackendEntry
    func readSmallFile(relativePath: String, maximumBytes: Int) async throws -> Data
    func openSource(
        relativePath: String,
        representation: RemoteFileRepresentation
    ) async throws -> any MediaTransportByteSource
    func shutdown() async
}

actor NFSClientBackend: NFSTransportBackend {
    private var session: NFSMountSession?

    func connect(host: String, exportPath: String, nfsPort: UInt16?) async throws {
        guard session == nil else {
            throw MediaTransportError.invalidInput(reason: "NFS backend already connected")
        }
        let client = NFSClient(host: host, nfsPort: nfsPort)
        session = try await client.mount(exportPath: exportPath)
    }

    func validate() async throws {
        let session = try requireSession()
        let attributes = try await session.rootAttributes()
        guard attributes.isDirectory else {
            throw MediaTransportError.protocolViolation(reason: "NFS export root is not a directory")
        }
    }

    func list(relativePath: String) async throws -> [NFSBackendEntry] {
        let session = try requireSession()
        let entries = try await session.list(relativePath: relativePath)
        return entries.compactMap { entry in
            guard let attributes = entry.attributes,
                  let kind = Self.remoteKind(attributes.type) else {
                return nil
            }
            return NFSBackendEntry(
                name: entry.name,
                kind: kind,
                size: kind == .directory ? nil : Int64(clamping: attributes.size),
                modifiedAt: attributes.modifiedAt,
                changeToken: attributes.changeToken
            )
        }
    }

    func stat(relativePath: String) async throws -> NFSBackendEntry {
        let session = try requireSession()
        let (_, attributes) = try await session.resolve(relativePath: relativePath)
        guard let kind = Self.remoteKind(attributes.type) else {
            throw MediaTransportError.unsupportedCapability("NFS file type")
        }
        return NFSBackendEntry(
            name: Self.lastComponent(of: relativePath),
            kind: kind,
            size: kind == .directory ? nil : Int64(clamping: attributes.size),
            modifiedAt: attributes.modifiedAt,
            changeToken: attributes.changeToken
        )
    }

    func readSmallFile(relativePath: String, maximumBytes: Int) async throws -> Data {
        let session = try requireSession()
        let (handle, attributes) = try await session.resolve(relativePath: relativePath)
        guard attributes.isRegularFile else {
            throw MediaTransportError.invalidInput(reason: "NFS small-file target is not a file")
        }
        guard attributes.size <= UInt64(maximumBytes) else {
            throw MediaTransportError.invalidInput(reason: "small-file bound exceeded")
        }
        guard attributes.size > 0 else { return Data() }
        return try await session.read(handle: handle, offset: 0, length: Int(attributes.size))
    }

    func openSource(
        relativePath: String,
        representation: RemoteFileRepresentation
    ) async throws -> any MediaTransportByteSource {
        let session = try requireSession()
        let (handle, attributes) = try await session.resolve(relativePath: relativePath)
        guard attributes.isRegularFile else {
            throw MediaTransportError.invalidInput(reason: "NFS source target is not a file")
        }
        guard representation.identity.kind == .modificationTime,
              let expectedModifiedAt = representation.identity.modifiedAt else {
            throw MediaTransportError.unsupportedRange(
                reason: "NFS playback requires a modification-time representation"
            )
        }
        let byteSize = representation.size
        let readerFactory: @Sendable () async throws -> NFSFileReader = {
            try await session.openReader(
                handle: handle,
                byteSize: byteSize,
                expectedModifiedAt: expectedModifiedAt
            )
        }
        return NFSByteSource(byteSize: byteSize, readerFactory: readerFactory)
    }

    func shutdown() async {
        await session?.shutdown()
        session = nil
    }

    private func requireSession() throws -> NFSMountSession {
        guard let session else {
            throw MediaTransportError.invalidInput(reason: "NFS backend not connected")
        }
        return session
    }

    static func remoteKind(_ type: NFSFileType) -> RemoteFileEntryKind? {
        switch type {
        case .directory: return .directory
        case .regular: return .file
        case .symlink, .other: return nil
        }
    }

    private static func lastComponent(of relativePath: String) -> String {
        relativePath.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? ""
    }
}

func mapNFSError(_ error: Error) -> MediaTransportError {
    if let transportError = error as? MediaTransportError {
        return transportError
    }
    if error is CancellationError {
        return .cancelled
    }
    guard let nfsError = error as? NFSError else {
        return .transport(code: (error as NSError).code)
    }
    switch nfsError {
    case .connectionFailed(let detail):
        HandoffDiagnostics.emit(
            "nfs CONNECT_FAILED \(HandoffDiagnostics.redactedDetail(detail))"
        )
        return .transport(code: -1)
    case .timeout:
        return .timeout
    case .cancelled:
        return .cancelled
    case .malformedResponse:
        return .protocolViolation(reason: "malformed NFS response")
    case .rpcDenied(let authError):
        return authError
            ? .authentication(reason: "NFS RPC credentials rejected")
            : .transport(code: -2)
    case .rpcUnsupported:
        return .unsupportedCapability("NFS RPC procedure")
    case .representationChanged:
        return .sourceChanged(reason: "NFS file changed since scan")
    case .invalidArgument:
        return .invalidInput(reason: "invalid NFS argument")
    case .status(let status):
        return mapNFSStatus(status)
    case .mountFailed(let status):
        switch status {
        case .accessDenied, .perm:
            // An export can deny access because it requires a privileged source port
            // that the tvOS sandbox cannot bind.
            return .permissionDenied
        case .noEntry, .notDirectory:
            return .invalidInput(reason: "NFS export path not found")
        default:
            return .transport(code: -3)
        }
    }
}

private func mapNFSStatus(_ status: NFSStatus) -> MediaTransportError {
    switch status {
    case .ok:
        return .transport(code: 0)
    case .perm, .accessDenied:
        return .permissionDenied
    case .stale:
        return .sourceChanged(reason: "NFS file handle went stale")
    case .noEntry:
        return .sourceChanged(reason: "NFS file no longer exists")
    case .notDirectory, .isDirectory, .invalidArgument, .nameTooLong:
        return .invalidInput(reason: "invalid NFS path")
    case .notSupported:
        return .unsupportedCapability("NFS operation")
    case .io, .serverFault:
        return .transport(code: -4)
    case .other(let code):
        return .transport(code: Int(code))
    }
}
