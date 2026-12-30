import CoreModels
import Foundation
import MediaTransportCore
import Network

struct FTPBackendEntry: Sendable, Equatable {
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

protocol FTPBackend: Sendable {
    func connect() async throws
    func supportsRestart() async -> Bool
    func list(path: String) async throws -> [FTPBackendEntry]
    func stat(path: String) async throws -> FTPBackendEntry
    func readSmallFile(path: String, maximumBytes: Int) async throws -> Data
    func read(
        path: String,
        at offset: Int64,
        length: Int,
        expected: RemoteFileRepresentation
    ) async throws -> Data
    func shutdown() async
}

typealias FTPBackendFactory = @Sendable () async throws -> any FTPBackend

func mapFTPError(_ error: Error) -> MediaTransportError {
    if let transportError = error as? MediaTransportError {
        return transportError
    }
    if error is CancellationError {
        return .cancelled
    }
    if let networkError = error as? NWError, case .tls = networkError {
        return .trust(reason: "FTP TLS negotiation failed")
    }
    if let protocolError = error as? FTPProtocolError {
        switch protocolError {
        case .tlsRequired:
            return .trust(reason: "FTP server requires TLS")
        case .unexpectedReply(let code):
            return mapReplyCode(code)
        case .passiveModeUnavailable, .malformedPassiveResponse:
            return .protocolViolation(reason: "FTP passive mode failed")
        case .malformedReply, .malformedListing:
            return .protocolViolation(reason: "malformed FTP response")
        case .dataConnectionFailed:
            return .transport(code: -1)
        case .transferIncomplete:
            return .sourceChanged(reason: "FTP transfer ended early")
        }
    }
    return .transport(code: (error as NSError).code)
}

func isRetryableFTPError(_ error: Error) -> Bool {
    switch mapFTPError(error) {
    case .timeout:
        return true
    case .transport(let code):
        return [
            -1, Int(ECONNRESET), Int(ECONNABORTED), Int(ENOTCONN), Int(EPIPE),
            Int(ETIMEDOUT), Int(ECONNREFUSED), Int(ENETDOWN), Int(ENETUNREACH),
            Int(EHOSTUNREACH), 425, 426,
        ].contains(code)
    default:
        return false
    }
}

func mapReplyCode(_ code: Int) -> MediaTransportError {
    switch code {
    case 530, 532:
        return .authentication(reason: "FTP login failed")
    case 550, 553:
        return .permissionDenied
    case 421:
        return .timeout
    case 425, 426:
        return .transport(code: code)
    default:
        return .transport(code: code)
    }
}

func validateFTPRepresentation(
    size: Int64,
    modifiedAt: Date?,
    against representation: RemoteFileRepresentation
) throws {
    guard size == representation.size,
          representation.consistency == .changeDetecting else {
        throw MediaTransportError.sourceChanged(reason: "FTP representation changed")
    }
    switch representation.identity.kind {
    case .modificationTime:
        guard modifiedAt == representation.identity.modifiedAt else {
            throw MediaTransportError.sourceChanged(reason: "FTP mtime changed")
        }
    case .strongETag, .fileIdentifier, .snapshot:
        throw MediaTransportError.sourceChanged(reason: "unexpected FTP identity")
    }
}
