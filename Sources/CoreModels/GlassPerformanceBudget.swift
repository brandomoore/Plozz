import Foundation

public struct GlassPerformanceBudget: Equatable, Sendable {
    public static let minimumMemoryBytes: UInt64 = 3 * 1024 * 1024 * 1024

    public var hardwareAllowsGlass: Bool

    public var contentIsDemanding: Bool

    public var contentIsHDR: Bool

    public init(
        hardwareAllowsGlass: Bool = true,
        contentIsDemanding: Bool = false,
        contentIsHDR: Bool = false
    ) {
        self.hardwareAllowsGlass = hardwareAllowsGlass
        self.contentIsDemanding = contentIsDemanding
        self.contentIsHDR = contentIsHDR
    }

    public static func forHardware(physicalMemoryBytes: UInt64) -> GlassPerformanceBudget {
        let allows = physicalMemoryBytes == 0 || physicalMemoryBytes >= minimumMemoryBytes
        return GlassPerformanceBudget(hardwareAllowsGlass: allows)
    }

    public var reducesTransparency: Bool {
        !hardwareAllowsGlass || contentIsDemanding
    }

    public static func contentIsDemanding(
        hdrFormat: PlaybackDiagnostics.HDRFormat?,
        width: Int?,
        bitrate: Double?
    ) -> Bool {
        if hdrFormat == .dolbyVision { return true }

        if let width, width >= 3_000, let hdrFormat, hdrFormat != .sdr { return true }

        if let bitrate, bitrate >= 50_000_000 { return true }

        return false
    }

    public static func contentIsDemanding(source: MediaSourceMetadata?) -> Bool {
        demand(for: source).isDemanding
    }

    public static func demand(
        for source: MediaSourceMetadata?,
        resolvedRange: SourceDynamicRange? = nil,
        probedWidth: Int? = nil
    ) -> (isDemanding: Bool, isHDR: Bool) {
        let video = source?.video
        let providerHDR = video.map {
            PlaybackDiagnostics.classifyHDR(
                videoRange: $0.videoRange,
                videoRangeType: $0.videoRangeType,
                colorTransfer: $0.colorTransfer,
                isDolbyVision: ($0.dolbyVisionProfile ?? 0) > 0
            )
        }
        let hdr = resolvedRange.map(Self.hdrFormat(for:))
            ?? providerHDR
            ?? .unknown
        let width = probedWidth ?? video?.width
        let demanding = contentIsDemanding(
            hdrFormat: hdr,
            width: width,
            bitrate: video?.bitrate.map(Double.init)
        )
        return (demanding, hdr != .sdr && hdr != .unknown)
    }

    private static func hdrFormat(for range: SourceDynamicRange) -> PlaybackDiagnostics.HDRFormat {
        switch range {
        case .sdr: return .sdr
        case .hlg: return .hlg
        case .hdr10: return .hdr10
        case .hdr10Plus: return .hdr10Plus
        case .dolbyVision: return .dolbyVision
        }
    }
}
