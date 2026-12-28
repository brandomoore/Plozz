import AetherEngine
import CoreModels
import FeaturePlayback
import Foundation

enum PlozzigenPlaybackFailure {
    static func addDecoderEvidence(to evidence: inout NetworkFilePlaybackEvidence, info: PlaybackErrorInfo?, error: Error?) {
        if let code = info?.ffmpegErrorCode, code < 0 { evidence.ffmpegCode = Int32(exactly: code) }
        guard let error else { return }
        // A thrown demux error can precede publication of engine.errorInfo.
        var underlying: NSError? = error as NSError
        for _ in 0..<6 {
            guard let current = underlying else { break }
            if current.domain == "AetherEngine.DemuxerError" {
                if let code = current.userInfo["AetherFFmpegErrorCode"] as? Int, code < 0 {
                    evidence.ffmpegCode = Int32(exactly: code)
                }
                if evidence.stage == .engine {
                    switch current.code {
                    case 0: evidence.reason = .demuxOpen
                    case 1: evidence.reason = .demuxStreamInfo
                    case 2: evidence.reason = .demuxRead
                    default: break
                    }
                }
                break
            }
            underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        if evidence.stage == .engine, let engineError = error as? AetherEngineError {
            switch engineError {
            case .noVideoStream: evidence.reason = .noVideoStream
            case .noAudioStream: evidence.reason = .noAudioStream
            default: break
            }
        }
    }

    static func classify(
        _ info: PlaybackErrorInfo?, fallbackError: Error? = nil
    ) -> StreamingPlaybackFailure? {
        let httpStatus = info.flatMap {
            ($0.kind == .sourceRefused || $0.kind == .sourceRateLimited)
                && $0.underlyingDomain == nil ? $0.underlyingCode : nil
        }
        let underlying = info.flatMap { info -> NSError? in
            guard let domain = info.underlyingDomain, let code = info.underlyingCode else { return nil }
            return NSError(domain: domain, code: code)
        } ?? (fallbackError as NSError?)
        let classified = NativePlaybackFailure.classify(underlying, httpStatus: httpStatus)
        guard let info else {
            return classified.kind == .unknown && classified.domain == nil ? nil : classified
        }
        var kind = classified.kind
        if info.kind == .sourceRateLimited {
            kind = .rateLimited
        } else if kind == .unknown {
            switch info.kind {
            case .storageExhausted: kind = .storageExhausted
            case .audioSessionFailed: kind = .audioOutputFailed
            case .dolbyVisionRequiresHardware, .demuxedAudioLiveUnsupported:
                kind = .unsupportedFormat
            case .softwarePipelineFailed, .audioBridgeProducedNoOutput: kind = .processingFailed
            case .noPlayableTrackWithinBudget, .liveReloadNeverReady: kind = .readinessTimedOut
            case .sourceCertificateRejected, .liveSourceUnavailable: kind = .network
            default: kind = .unknown
            }
        }
        var underlyingErrors = classified.underlyingErrors
        if underlyingErrors.isEmpty, let code = info.underlyingCode, httpStatus == nil {
            underlyingErrors = [.init(domain: info.underlyingDomain, code: code)]
        }
        return .init(
            kind: kind, domain: classified.domain, code: classified.code, httpStatus: classified.httpStatus,
            engineFailure: .init(rawValue: info.kind.rawValue) ?? .unknown,
            underlyingErrors: underlyingErrors
        )
    }
}
