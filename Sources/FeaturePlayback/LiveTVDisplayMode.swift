#if canImport(AVFoundation)
import CoreModels
import Foundation
#if os(tvOS)
import AVFoundation
import AVKit
import CoreMedia
import UIKit
#endif

enum LiveTVDisplayMode: Equatable, Sendable {
    case menu
    case sdr50
    case sdr60
    case hdr(HDRDisplayMode, refreshRate: Float)

    var dynamicRange: HDRDisplayMode {
        if case .hdr(let range, _) = self { return range }
        return .sdr
    }
}

enum LiveTVDisplayModePolicy {
    static func mode(
        range: SourceDynamicRange?, frameRate: Double?, hasPicture: Bool, menuIsFiftyHertz: Bool,
        currentMode: LiveTVDisplayMode = .menu
    ) -> LiveTVDisplayMode? {
        guard let range else { return nil }
        guard let frameRate, frameRate > 0 else {
            guard hasPicture else { return nil }
            if range.isHDR { return .hdr(HDRDisplayMode(range), refreshRate: 60) }
            if case .hdr = currentMode { return .menu }
            return nil
        }
        let fiftyHertz = isFiftyHertzFamily(frameRate)
        if range.isHDR {
            return .hdr(HDRDisplayMode(range), refreshRate: fiftyHertz ? 50 : 60)
        }
        if fiftyHertz == menuIsFiftyHertz { return .menu }
        return fiftyHertz ? .sdr50 : .sdr60
    }

    static func isFiftyHertzFamily(_ frameRate: Double) -> Bool {
        abs(frameRate - 25) < 0.5 || abs(frameRate - 50) < 1
    }
}

@MainActor
protocol LiveTVDisplayManagerTarget: AnyObject {
    var preferredCriteriaObject: AnyObject? { get set }
}

#if os(tvOS)
extension AVDisplayManager: LiveTVDisplayManagerTarget {
    var preferredCriteriaObject: AnyObject? {
        get { preferredDisplayCriteria }
        set { preferredDisplayCriteria = newValue as? AVDisplayCriteria }
    }
}
#endif

@MainActor
final class LiveTVDisplayModeController {
    private(set) var mode: LiveTVDisplayMode = .menu
    private var menuIsFiftyHertz = false
    private weak var appliedManager: (any LiveTVDisplayManagerTarget)?
    private var appliedCriteria: AnyObject?
    private let write: (@MainActor (LiveTVDisplayMode) -> Bool)?
    private let managerProvider: @MainActor () -> (any LiveTVDisplayManagerTarget)?
    private let criteriaProvider: @MainActor (LiveTVDisplayMode) -> AnyObject?
    private let refreshRate: @MainActor () -> Int

    init(
        write: (@MainActor (LiveTVDisplayMode) -> Bool)? = nil,
        refreshRate: (@MainActor () -> Int)? = nil
    ) {
        self.write = write
        self.managerProvider = Self.currentDisplayManager
        self.criteriaProvider = Self.criteriaObject(for:)
        self.refreshRate = refreshRate ?? Self.screenRefreshRate
    }

    init(
        manager: @escaping @MainActor () -> (any LiveTVDisplayManagerTarget)?,
        criteria: @escaping @MainActor (LiveTVDisplayMode) -> AnyObject?,
        refreshRate: (@MainActor () -> Int)? = nil
    ) {
        self.write = nil
        self.managerProvider = manager
        self.criteriaProvider = criteria
        self.refreshRate = refreshRate ?? Self.screenRefreshRate
    }

    func change(
        range: SourceDynamicRange?, frameRate: Double?, hasPicture: Bool, isAudioOnly: Bool = false
    ) -> LiveTVDisplayMode? {
        if mode == .menu { menuIsFiftyHertz = refreshRate() == 50 }
        if isAudioOnly {
            return mode == .menu ? nil : .menu
        }
        let wanted = LiveTVDisplayModePolicy.mode(
            range: range, frameRate: frameRate, hasPicture: hasPicture,
            menuIsFiftyHertz: menuIsFiftyHertz, currentMode: mode)
        return wanted == mode ? nil : wanted
    }

    func reconcile(
        isExpanded: Bool, isActive: Bool, isAuthorized: Bool, isMultiview: Bool,
        range: SourceDynamicRange?, frameRate: Double?, hasPicture: Bool, isAudioOnly: Bool = false
    ) -> LiveTVDisplayMode? {
        guard isExpanded, isActive, isAuthorized, !isMultiview else {
            reset()
            return nil
        }
        return change(range: range, frameRate: frameRate, hasPicture: hasPicture, isAudioOnly: isAudioOnly)
    }

    func reset() { apply(.menu) }

    func apply(_ wanted: LiveTVDisplayMode) {
        guard wanted != mode else { return }
        let applied = write?(wanted) ?? writeToManager(wanted)
        guard applied else { return }
        mode = wanted
    }

    private func writeToManager(_ wanted: LiveTVDisplayMode) -> Bool {
        if wanted == .menu {
            if let manager = appliedManager, let appliedCriteria,
               manager.preferredCriteriaObject === appliedCriteria {
                manager.preferredCriteriaObject = nil
            }
            appliedManager = nil
            appliedCriteria = nil
            return true
        }
        guard let manager = managerProvider() ?? appliedManager,
              let nextCriteria = criteriaProvider(wanted) else { return false }
        if let previous = appliedManager, previous !== manager,
           let previousCriteria = appliedCriteria,
           previous.preferredCriteriaObject === previousCriteria {
            previous.preferredCriteriaObject = nil
        }
        manager.preferredCriteriaObject = nextCriteria
        appliedManager = manager
        appliedCriteria = manager.preferredCriteriaObject ?? nextCriteria
        return true
    }

    private static func screenRefreshRate() -> Int {
        #if os(tvOS)
        UIScreen.main.maximumFramesPerSecond
        #else
        60
        #endif
    }

    private static func currentDisplayManager() -> (any LiveTVDisplayManagerTarget)? {
        #if os(tvOS)
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        return (windows.first(where: \.isKeyWindow) ?? windows.first)?.avDisplayManager
        #else
        return nil
        #endif
    }

    private static func criteriaObject(for mode: LiveTVDisplayMode) -> AnyObject? {
        #if os(tvOS)
        return criteria(for: mode)
        #else
        return nil
        #endif
    }

    #if os(tvOS)
    static func criteria(for mode: LiveTVDisplayMode) -> AVDisplayCriteria? {
        switch mode {
        case .menu:
            return nil
        case .sdr50, .sdr60:
            return makeCriteria(codec: kCMVideoCodecType_H264, refreshRate: mode == .sdr50 ? 50 : 60, extensions: [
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
