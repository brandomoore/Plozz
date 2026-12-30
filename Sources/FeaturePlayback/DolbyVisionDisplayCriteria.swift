#if canImport(AVFoundation)
import Foundation
import AVFoundation
import CoreMedia
import CoreModels

/// Unlike AVPlayerViewController, a custom AVPlayerLayer player must set preferredDisplayCriteria
/// itself for tvOS to switch display modes.
enum HDRDisplayMode: Equatable {
    case sdr
    case hdr10
    case hlg
    case dolbyVision

    init(_ metadata: MediaSourceMetadata?) {
        self.init(SourceDynamicRange.providerHint(from: metadata) ?? .sdr)
    }

    init(_ range: SourceDynamicRange) {
        switch range {
        case .sdr: self = .sdr
        case .hlg: self = .hlg
        case .hdr10, .hdr10Plus: self = .hdr10
        case .dolbyVision: self = .dolbyVision
        }
    }

    var isHDR: Bool { self != .sdr }
}

#if os(tvOS)
/// HLS can need an HDR request before tracks load, but synthetic criteria lack the full stream
/// description and must give way to the asset's preferred criteria.
func makeDisplayCriteria(mode: HDRDisplayMode, metadata: MediaSourceMetadata?) -> AVDisplayCriteria? {
    guard mode != .sdr else { return nil }

    let width = Int32(metadata?.video?.width ?? 3840)
    let height = Int32(metadata?.video?.height ?? 2160)
    // A refresh rate of zero tells tvOS to change dynamic range without changing the current
    // refresh rate.
    let refreshRate = Float(metadata?.video?.frameRate ?? 0)

    let dolbyVisionCodecType: CMVideoCodecType = 0x64766831 // 'dvh1'
    let codecType: CMVideoCodecType = (mode == .dolbyVision)
        ? dolbyVisionCodecType
        : kCMVideoCodecType_HEVC

    let transferFunction: CFString = (mode == .hlg)
        ? kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
        : kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ

    let extensions: [CFString: Any] = [
        kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
        kCMFormatDescriptionExtension_TransferFunction: transferFunction,
        kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020,
    ]

    var formatDescription: CMVideoFormatDescription?
    let status = CMVideoFormatDescriptionCreate(
        allocator: kCFAllocatorDefault,
        codecType: codecType,
        width: width,
        height: height,
        extensions: extensions as CFDictionary,
        formatDescriptionOut: &formatDescription
    )
    guard status == noErr, let formatDescription else { return nil }

    return AVDisplayCriteria(refreshRate: refreshRate, formatDescription: formatDescription)
}

/// Synthetic PQ criteria can prevent AVPlayer from passing per-frame HDR10+ metadata to the
/// display, so wait for AVFoundation's criteria.
func nativeBootstrapDisplayCriteria(metadata: MediaSourceMetadata?) -> AVDisplayCriteria? {
    guard SourceDynamicRange.providerHint(from: metadata) != .hdr10Plus else { return nil }
    return makeDisplayCriteria(mode: HDRDisplayMode(metadata), metadata: metadata)
}
#endif
#endif
