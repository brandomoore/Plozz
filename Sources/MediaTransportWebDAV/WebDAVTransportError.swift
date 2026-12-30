import Foundation
import CoreModels
import MediaTransportCore
import MediaTransportHTTP

func mapWebDAVError(_ error: Error) -> MediaTransportError {
    if let mapped = error as? MediaTransportError {
        return mapped
    }
    if error is CancellationError {
        return .cancelled
    }
    guard let transportError = error as? TransportError else {
        if let urlError = error as? URLError {
            return urlError.code == .cancelled ? .cancelled : .transport(code: urlError.code.rawValue)
        }
        return .transport(code: (error as NSError).code)
    }

    HandoffDiagnostics.emit("webdav TRANSPORT_FAILURE error=\(transportError.description)")
    NetworkFileRequestCapture.current?.update { request in
        switch transportError {
        case .tooManyRedirects: request.rejection = .tooManyRedirects
        case .responseTooLarge: request.rejection = .responseTooLarge
        case .tooManyEntries: request.rejection = .tooManyEntries
        case .protocolError(let status, _):
            request.rejection = .protocolError
            if (100...599).contains(status) { request.status = status }
        default:
            request.rejection = .init(rawValue: transportError.description)
        }
    }
    switch transportError {
    case .cancelled:
        return .cancelled

    case .transport(let code):
        return .transport(code: code)
    case .deliveryConnectionFailed:
        return .transport(code: URLError.cannotConnectToHost.rawValue)

    case .authenticationFailed,
         .authenticationSchemeNotPermitted,
         .cleartextCredentialRejected:
        return .authentication(reason: transportError.description)

    case .trustEvaluationFailed, .trustPinMismatch:
        return .trust(reason: transportError.description)

    case .sourceChanged, .rangeValidationFailed:
        return .sourceChanged(reason: transportError.description)

    case .rangeNotSupported, .seekableRequiresStrongETag, .seekableRequiresValidator:
        return .unsupportedRange(reason: transportError.description)

    case .invalidOrigin,
         .crossOriginRedirectRejected,
         .insecureRedirectDowngradeRejected,
         .tooManyRedirects,
         .sessionConfigurationMismatch,
         .malformedMultistatus,
         .responseTooLarge,
         .tooManyEntries,
         .pathEscapesRoot:
        return .protocolViolation(reason: transportError.description)

    case .protocolError(let status, _):
        return mapWebDAVHTTPStatus(status)
    }
}

func mapWebDAVHTTPStatus(_ status: Int) -> MediaTransportError {
    switch status {
    case 401:
        return .authentication(reason: "unauthorized (401)")
    case 403:
        return .permissionDenied
    case 408, 504:
        return .timeout
    case 423, 429, 507:
        return .resourceBusy
    case 500...599:
        return .transport(code: status)
    default:
        return .protocolViolation(reason: "unexpected HTTP status \(status)")
    }
}
