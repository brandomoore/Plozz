#if canImport(AVFoundation)
import CoreModels
import Foundation
#if os(tvOS)
import AVFoundation
import AVKit
import CoreMedia
import UIKit
#endif

/// The display mode Live TV holds the TV in on tvOS. Engines never match the display in Live TV;
/// this one host-owned request does, and only when a channel needs it.
///
/// - `menu`: no request, so the TV stays in the Apple TV's menu format (60 Hz SDR is the expected one).
/// - `sdr50`: a full-screen 25 or 50 fps channel, which judders when converted to 60 Hz.
/// - `hdr`: a full-screen HDR channel, at its own frame-rate family.
enum LiveTVDisplayMode: Equatable, Sendable {
    case menu
    case sdr50
    case hdr(HDRDisplayMode, refreshRate: Float)
}

enum LiveTVDisplayModePolicy {
    /// The mode a full-screen channel needs, or `nil` while its frame rate and range are not both known (keep the current mode).
    /// 59.94/60, 29.97/30 and film rates all play at the menu's 60 Hz: a switch for them would blank the TV for nothing.
    static func mode(range: SourceDynamicRange?, frameRate: Double?) -> LiveTVDisplayMode? {
        guard let range, let frameRate, frameRate > 0 else { return nil }
        let fiftyHertz = isFiftyHertzFamily(frameRate)
        if range.isHDR {
            return .hdr(HDRDisplayMode(range), refreshRate: fiftyHertz ? 50 : 60)
        }
        return fiftyHertz ? .sdr50 : .menu
    }

    /// 25 or 50 fps, the PAL family (Europe, the Middle East and most of the world outside the Americas).
    static func isFiftyHertzFamily(_ frameRate: Double) -> Bool {
        abs(frameRate - 25) < 0.5 || abs(frameRate - 50) < 1
    }
}

/// Holds Live TV's display request. Changes only for a full-screen channel that needs another mode; Back to the guide and
/// browsing previews keep it, and `reset()` returns the TV to the menu format once when Live TV is left.
@MainActor
final class LiveTVDisplayModeController {
    private(set) var mode: LiveTVDisplayMode = .menu
    private let write: @MainActor (LiveTVDisplayMode) -> Void

    init(write: (@MainActor (LiveTVDisplayMode) -> Void)? = nil) {
        self.write = write ?? Self.writeToKeyWindow
    }

    /// A full-screen channel's facts. Unknown facts keep the current mode.
    func fullScreenChannel(range: SourceDynamicRange?, frameRate: Double?) {
        guard let wanted = LiveTVDisplayModePolicy.mode(range: range, frameRate: frameRate) else { return }
        apply(wanted)
    }

    /// Live TV is gone: the TV goes back to the menu format.
    func reset() { apply(.menu) }

    private func apply(_ wanted: LiveTVDisplayMode) {
        guard wanted != mode else { return }
        mode = wanted
        write(wanted)
    }

    private static func writeToKeyWindow(_ mode: LiveTVDisplayMode) {
        #if os(tvOS)
        guard let manager = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.avDisplayManager else { return }
        manager.preferredDisplayCriteria = criteria(for: mode)
        #endif
    }

    #if os(tvOS)
    static func criteria(for mode: LiveTVDisplayMode) -> AVDisplayCriteria? {
        switch mode {
        case .menu:
            return nil
        case .sdr50:
            return makeCriteria(codec: kCMVideoCodecType_H264, refreshRate: 50, extensions: [
                kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2,
                kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_ITU_R_709_2,
                kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2,
            ])
        case .hdr(let range, let refreshRate):
            return makeCriteria(
                codec: range == .dolbyVision ? 0x64766831 /* 'dvh1' */ : kCMVideoCodecType_HEVC,
                refreshRate: refreshRate,
                extensions: [
                    kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_2020,
                    kCMFormatDescriptionExtension_TransferFunction: range == .hlg
                        ? kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
                        : kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ,
                    kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_2020,
                ]
            )
        }
    }

    private static func makeCriteria(
        codec: CMVideoCodecType, refreshRate: Float, extensions: [CFString: Any]
    ) -> AVDisplayCriteria? {
        var description: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, codecType: codec, width: 1920, height: 1080,
            extensions: extensions as CFDictionary, formatDescriptionOut: &description
        )
        guard status == noErr, let description else { return nil }
        return AVDisplayCriteria(refreshRate: refreshRate, formatDescription: description)
    }
    #endif
}
#endif
