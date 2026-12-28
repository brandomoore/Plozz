import AetherEngine
import CoreModels
import Foundation
import MediaTransportCore

extension TransportIOReader {
    package static func playbackSource(
        for locator: NetworkFileLocator, resolvedSource: MediaTransportResolvedSource
    ) -> (reader: TransportIOReader, source: MediaSource) {
        let formatHint = networkFileFormatHint(for: locator)
        let reader = TransportIOReader(resolvedSource: resolvedSource, discImageProbeEnabled: formatHint == nil)
        return (reader, .custom(reader, formatHint: formatHint))
    }

    /// A nil hint lets AetherEngine probe from content.
    private static func networkFileFormatHint(for locator: NetworkFileLocator) -> String? {
        switch locator.formatHint.container
            ?? (locator.relativePath as NSString).pathExtension.lowercased() {
        case "mkv":                 return "matroska"
        case "webm":                return "webm"
        case "mp4", "m4v", "mov":   return "mp4"
        case "ts", "m2ts", "mts":   return "mpegts"
        case "avi":                 return "avi"
        default:                    return nil
        }
    }

    private static func networkFileReason(_ error: Error) -> NetworkFilePlaybackEvidence.Reason {
        if error is CancellationError { return .cancelled }
        guard let error = error as? MediaTransportError else { return .other }
        switch error {
        case .invalidInput: return .invalidInput
        case .unsupportedCapability: return .unsupportedCapability
        case .unsupportedRange: return .unsupportedRange
        case .authentication: return .authentication
        case .trust: return .trust
        case .permissionDenied: return .permissionDenied
        case .protocolViolation: return .protocolViolation
        case .timeout: return .timeout
        case .resourceBusy: return .resourceBusy
        case .sourceChanged: return .sourceChanged
        case .cancelled: return .cancelled
        case .transport: return .transport
        }
    }

    package static func networkFileError(_ error: Error, stage: NetworkFilePlaybackEvidence.Stage) -> NetworkFilePlaybackEvidence {
        var evidence = NetworkFilePlaybackEvidence(stage: stage)
        evidence.reason = networkFileReason(error)
        if case .transport(let code) = error as? MediaTransportError {
            evidence.transportCode = Int32(exactly: code)
        } else if let error = error as? URLError {
            evidence.reason = error.code == .cancelled ? .cancelled : .transport
            evidence.transportCode = Int32(exactly: error.code.rawValue)
        }
        return evidence
    }
}
