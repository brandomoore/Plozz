import Foundation
#if canImport(VideoToolbox)
import VideoToolbox
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif

// MARK: - MediaCapabilities

public struct MediaCapabilities: Sendable, Equatable {

    // MARK: Video decode

    public var supportsHEVC: Bool
    public var supportsAV1: Bool

    // MARK: Display HDR

    public var supportsHDR10: Bool
    public var supportsHLG: Bool
    public var supportsDolbyVision: Bool

    public var isHDRPlaybackEligible: Bool?

    // MARK: Audio output

    public var maxOutputChannels: Int
    public var supportsAtmos: Bool
    public var supportsDTSPassthrough: Bool

    public init(
        supportsHEVC: Bool = true,
        supportsAV1: Bool = false,
        supportsHDR10: Bool = true,
        supportsHLG: Bool = true,
        supportsDolbyVision: Bool = false,
        maxOutputChannels: Int = 2,
        supportsAtmos: Bool = false,
        supportsDTSPassthrough: Bool = false,
        isHDRPlaybackEligible: Bool? = nil
    ) {
        self.supportsHEVC = supportsHEVC
        self.supportsAV1 = supportsAV1
        self.supportsHDR10 = supportsHDR10
        self.supportsHLG = supportsHLG
        self.supportsDolbyVision = supportsDolbyVision
        self.maxOutputChannels = max(2, maxOutputChannels)
        self.supportsAtmos = supportsAtmos
        self.supportsDTSPassthrough = supportsDTSPassthrough
        self.isHDRPlaybackEligible = isHDRPlaybackEligible
    }

    public static let `default` = MediaCapabilities()

    public static let plozzigenVideoCodecs = PlozzigenMediaFormats.videoCodecs
}

// MARK: - Supporting value types

/// These raw values go directly to Jellyfin as VideoRangeType tokens.
public enum HDRRange: String, Sendable, Equatable, CaseIterable {
    case sdr = "SDR"
    case hlg = "HLG"
    case hdr10 = "HDR10"
    case hdr10Plus = "HDR10Plus"
    case dolbyVision = "DOVI"
    case dolbyVisionWithHDR10 = "DOVIWithHDR10"
    case dolbyVisionWithHLG = "DOVIWithHLG"
    case dolbyVisionWithSDR = "DOVIWithSDR"
}

public enum PassthroughAudioCodec: String, Sendable, Equatable, CaseIterable {
    case ac3
    case eac3
    case dts
    case dtsHD = "dts-hd"
}

public enum DirectPlayVideoCodec: String, Codable, Sendable, Equatable, CaseIterable {
    case h264
    case hevc
    case av1
}

// MARK: - Policy helpers (pure, dependency-free, Linux-testable)

extension MediaCapabilities {
    /// HDR10+ carries an HDR10-compatible base layer, so an HDR10-only display does not require
    /// server transcoding.
    public var allowedHDRRanges: [HDRRange] {
        var ranges: [HDRRange] = [.sdr]
        if supportsHLG { ranges.append(.hlg) }
        if supportsHDR10 { ranges.append(contentsOf: [.hdr10, .hdr10Plus]) }
        if supportsDolbyVision {
            ranges.append(contentsOf: [
                .dolbyVision,            // Profile 5
                .dolbyVisionWithHDR10,   // Profile 8.1
                .dolbyVisionWithHLG,     // Profile 8.4
                .dolbyVisionWithSDR      // Profile 8.2
            ])
        }
        return ranges
    }

    public var allowedPassthroughAudioCodecs: [PassthroughAudioCodec] {
        var codecs: [PassthroughAudioCodec] = [.ac3, .eac3]
        if supportsDTSPassthrough {
            codecs.append(contentsOf: [.dts, .dtsHD])
        }
        return codecs
    }

    public var allowedDirectPlayVideoCodecs: [DirectPlayVideoCodec] {
        var codecs: [DirectPlayVideoCodec] = [.h264]
        if supportsHEVC { codecs.append(.hevc) }
        if supportsAV1 { codecs.append(.av1) }
        return codecs
    }

    public var recommendedMaxAudioChannels: Int {
        max(2, maxOutputChannels)
    }
}

// MARK: - Hardware detection

extension MediaCapabilities {
    public static func detected() -> MediaCapabilities {
        var caps = MediaCapabilities.default

        #if canImport(VideoToolbox)
        let hevc = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        caps.supportsHEVC = hevc
        if #available(tvOS 16.0, iOS 16.0, macOS 13.0, *) {
            caps.supportsAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        } else {
            caps.supportsAV1 = false
        }
        caps.supportsHDR10 = hevc
        caps.supportsHLG = hevc
        caps.supportsDolbyVision = hevc
        #endif

        #if canImport(AVFoundation) && (os(iOS) || os(tvOS) || os(macOS) || os(visionOS))
        caps.isHDRPlaybackEligible = AVPlayer.eligibleForHDRPlayback
        #endif

        #if canImport(AVFoundation) && (os(iOS) || os(tvOS) || os(watchOS) || os(visionOS))
        let channels = detectedMaxOutputChannels()
        caps.maxOutputChannels = channels
        caps.supportsAtmos = channels > 2
        #endif

        return caps
    }

    #if canImport(AVFoundation) && (os(iOS) || os(tvOS) || os(watchOS) || os(visionOS))
    private static func detectedMaxOutputChannels() -> Int {
        let session = AVAudioSession.sharedInstance()
        let sessionMax = session.maximumOutputNumberOfChannels
        let routeMax = session.currentRoute.outputs
            .map { $0.channels?.count ?? 0 }
            .max() ?? 0
        let channels = max(sessionMax, routeMax)
        return channels > 0 ? channels : 2
    }
    #endif
}
