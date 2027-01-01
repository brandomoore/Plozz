import Foundation

public enum LiveChannelPlaybackFailure: Equatable, Sendable {
    case startupTimedOut
    case videoNotDecoded(codec: String?)
    case bufferingTimedOut
    case recoveryExhausted
    case engine(AppError)
    case input(LiveChannelInputError)
    case library(LibraryChannelError)
    case ended
    case initializationFailed

    public var message: LocalizedStringResource {
        switch self {
        case .startupTimedOut: "The player did not present channel video before the startup time limit."
        case .videoNotDecoded: "Audio is playing, but this channel’s video could not be decoded."
        case .bufferingTimedOut: "The player did not resume channel video before the buffering time limit."
        case .recoveryExhausted: "The player could not recover this channel within its retry limit."
        case .engine(let error): Self.engineMessage(error)
        case .input(let error): error.message
        case .library(let error): error.message
        case .ended: "The channel’s stream ended."
        case .initializationFailed: "The player could not be started."
        }
    }

    public static func engineMessage(_ error: AppError) -> LocalizedStringResource {
        switch error {
        case .notFound:
            "The channel provider could not find this stream."
        case .unauthorized, .invalidCredentials:
            "The channel provider did not authorize access to this stream."
        case .accessRestricted:
            "The provider has restricted access to this stream."
        case .serverUnreachable:
            "Plozz could not reach the channel’s streaming server."
        case .rateLimited:
            "The channel provider is limiting requests."
        case .conflict:
            "No tuner is currently available. Keep watching or try again later."
        case .invalidResponse:
            "The channel’s playlist or video data could not be opened."
        case .decoding:
            "The player could not decode this channel’s audio or video."
        case .cancelled:
            "Opening this channel was cancelled."
        default:
            "Plozz could not start playback. No more specific cause was captured."
        }
    }

    var videoNotDecodedCodecField: String? {
        guard case .videoNotDecoded(let codec) = self else { return nil }
        let name = codec?.lowercased() ?? ""
        let isFourCharacterName = (3...4).contains(name.count)
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return isFourCharacterName ? name : "unknown"
    }

    var diagnosticCode: String {
        switch self {
        case .startupTimedOut: "startupTimedOut"
        case .videoNotDecoded: "videoNotDecoded"
        case .bufferingTimedOut: "bufferingTimedOut"
        case .recoveryExhausted: "recoveryExhausted"
        case .input: "unsupportedSource"
        case .library: "library"
        case .ended: "ended"
        case .initializationFailed: "initializationFailed"
        case .engine(let error):
            switch error {
            case .serverUnreachable: "serverUnreachable"
            case .invalidResponse: "invalidResponse"
            case .unauthorized: "unauthorized"
            case .invalidCredentials: "invalidCredentials"
            case .accessRestricted: "accessRestricted"
            case .notFound: "notFound"
            case .rateLimited: "rateLimited"
            case .conflict: "tunerUnavailable"
            case .decoding: "decoding"
            case .cancelled: "cancelled"
            default: "unknown"
            }
        }
    }
}

public struct LiveChannelFailureReport: Equatable, Sendable {
    public let failure: LiveChannelPlaybackFailure
    public let diagnostic: PlaybackFailureDiagnostic?
    public let delivery: PlaybackDeliveryEvidence?

    public init(
        failure: LiveChannelPlaybackFailure, diagnostic: PlaybackFailureDiagnostic? = nil,
        delivery: PlaybackDeliveryEvidence? = nil
    ) {
        self.failure = failure
        self.diagnostic = diagnostic
        self.delivery = delivery
    }

    public var deliveryEvidence: PlaybackDeliveryEvidence? { diagnostic?.evidence?.delivery ?? delivery }

    public var message: LocalizedStringResource {
        if case .engine(.invalidResponse) = failure,
           let diagnostic, diagnostic.reason == .invalidResponse,
           diagnostic.httpStatus.map({ (200...299).contains($0) }) == true,
           let message = diagnostic.format.nonVideoMessage {
            return message
        }
        if case .engine(.invalidResponse) = failure,
           let diagnostic, diagnostic.engineFailure == .nativeItemFailed,
           diagnostic.evidence?.firstFrameReady == false,
           let root = diagnostic.evidence?.delivery?.root,
           root.method == .get, root.outcome == .complete, root.format == .html {
            let status = diagnostic.httpStatus ?? root.status
            if let message = PlaybackDiagnosticReport.providerMessage(
                httpStatus: status, networkCode: diagnostic.domain == .url ? diagnostic.code : nil
            ) {
                return message
            }
            if status.map({ (200...299).contains($0) }) != false,
               let message = root.format.nonVideoMessage {
                return message
            }
        }
        return switch failure {
        case .engine(.conflict): failure.message
        case .engine:
            PlaybackDiagnosticReport.providerMessage(
                httpStatus: diagnostic?.httpStatus,
                networkCode: diagnostic?.domain == .url ? diagnostic?.code : nil
            ) ?? diagnostic?.engineFailure.message ?? failure.message
        case .startupTimedOut:
            capturedMessage ?? deliveryEvidence?.observedCause(sinceVideo: false) ?? failure.message
        case .bufferingTimedOut, .ended:
            capturedMessage ?? deliveryEvidence?.observedCause(sinceVideo: true) ?? failure.message
        default: failure.message
        }
    }

    private var capturedMessage: LocalizedStringResource? {
        PlaybackDiagnosticReport.providerMessage(
            httpStatus: diagnostic?.httpStatus, networkCode: diagnostic?.domain == .url ? diagnostic?.code : nil
        )
    }
}

extension PlaybackDeliveryEvidence {
    func observedCause(sinceVideo: Bool) -> LocalizedStringResource? {
        let failures = sinceVideo
            ? recent.filter { $0.outcome == .upstreamFailure || ($0.status ?? 0) >= 400 }
            : [firstFailure].compactMap(\.self) + recent.filter { ($0.status ?? 0) >= 400 }
        for request in failures {
            let status = request.status.flatMap { (400...599).contains($0) ? $0 : nil }
            if let message = PlaybackDiagnosticReport.providerMessage(httpStatus: status, networkCode: request.networkCode) {
                return message
            }
            if let status, request.outcome != .pending {
                return "The provider refused the stream (HTTP \(String(status)))."
            }
        }
        guard !sinceVideo, let root else { return nil }
        if root.status == nil, root.outcome != .complete {
            return "The provider did not respond to the request for this channel."
        }
        if let status = root.status, (200...299).contains(status), root.outcome != .complete, root.receivedBytes == 0 {
            return "The provider accepted the request but sent no data for this channel."
        }
        let segments = recent.filter { $0.resource == .child && $0.method == .get }
        if root.outcome == .complete, root.playlist?.isMaster == false,
           !segments.isEmpty, segments.allSatisfy({ $0.receivedBytes == 0 }) {
            return "The provider sent the channel’s playlist but no video."
        }
        return nil
    }
}
