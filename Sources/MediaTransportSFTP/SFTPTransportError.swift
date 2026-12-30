import Foundation
import MediaTransportCore

struct SFTPStatusError: Error, Equatable {
    let code: SFTP.StatusCode
}

func mapSFTPStatus(_ code: SFTP.StatusCode) -> MediaTransportError {
    switch code {
    case .ok, .eof:
        return .protocolViolation(reason: "unexpected SFTP status")
    case .noSuchFile:
        return .invalidInput(reason: "no such SFTP file")
    case .permissionDenied:
        return .permissionDenied
    case .noConnection, .connectionLost:
        return .timeout
    case .operationUnsupported:
        return .unsupportedCapability("SFTP operation")
    case .failure, .badMessage, .unknown:
        return .transport(code: Int(code.rawValue))
    }
}

func mapSFTPError(_ error: Error) -> MediaTransportError {
    if let transportError = error as? MediaTransportError {
        return transportError
    }
    if let statusError = error as? SFTPStatusError {
        return mapSFTPStatus(statusError.code)
    }
    if error is CancellationError {
        return .cancelled
    }
    return .transport(code: (error as NSError).code)
}
