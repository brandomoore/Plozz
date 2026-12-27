import Foundation
import os

#if os(tvOS)
public enum HDMIAudioFormat: String, CaseIterable, Sendable {
    case ac3 = "AC-3"
    case eac3 = "E-AC-3"
    case dts = "DTS core"
    case dtsHD = "DTS-HD"
    case trueHD = "TrueHD"

    var sampleResource: String {
        switch self {
        case .ac3: "Room-ac3"
        case .eac3: "Room-eac3"
        case .dts: "Room-dts"
        case .trueHD: "Room-truehd"
        case .dtsHD: "Room-dtshd"
        }
    }
}

public enum SpeakerChannel: Sendable, Hashable {
    case frontLeft, center, frontRight, surroundRight, rearRight, rearLeft, surroundLeft, subwoofer
    case heightFrontLeft, heightFrontRight, heightRearRight, heightRearLeft
}

public enum ChannelLayout: String, Sendable {
    case fiveOne = "5.1"
    case sevenOne = "7.1"
    case fiveOneFour = "5.1.4"

    public var speakers: [SpeakerChannel] {
        switch self {
        case .fiveOne: [.frontLeft, .center, .frontRight, .surroundRight, .surroundLeft, .subwoofer]
        case .sevenOne: [.frontLeft, .center, .frontRight, .surroundRight, .rearRight, .rearLeft, .surroundLeft, .subwoofer]
        case .fiveOneFour: [.frontLeft, .center, .frontRight, .surroundRight, .surroundLeft,
                            .heightFrontLeft, .heightFrontRight, .heightRearRight, .heightRearLeft, .subwoofer]
        }
    }
}

/// The source layout and cue order, not a claim about the connected receiver.
public enum HDMIAudioSample: Sendable, Hashable {
    case lpcm
    case encoded(HDMIAudioFormat)
    case dtsHDHighBitRate
    case height

    public var passthroughFormat: HDMIAudioFormat? {
        switch self {
        case .lpcm: nil
        case .encoded(let format): format
        case .height, .dtsHDHighBitRate: .dtsHD
        }
    }

    public var name: String {
        passthroughFormat?.rawValue ?? "LPCM"
    }

    public var layout: ChannelLayout {
        switch self {
        case .lpcm, .dtsHDHighBitRate: .sevenOne
        case .encoded: .fiveOne
        case .height: .fiveOneFour
        }
    }

    public var duration: TimeInterval { 8 + 2 * Double(layout.speakers.count) }

    public func solo(at time: TimeInterval) -> SpeakerChannel? {
        guard time >= 4, time < duration - 4 else { return nil }
        return layout.speakers[Int((time - 4) / 2)]
    }

    public var assetName: String {
        switch self {
        case .lpcm: "Room-lpcm"
        case .encoded(let format): format.sampleResource
        case .dtsHDHighBitRate: "Room-dtshd71"
        case .height: "Room-height"
        }
    }

    public func url(in bundle: Bundle) -> URL? {
        bundle.url(forResource: assetName, withExtension: self == .lpcm ? "flac" : "mka", subdirectory: "HDMITests")
    }
}

/// The receiver is connected to this Apple TV, not to the viewer's profile.
public struct HDMIAudioPassthrough: RawRepresentable, Hashable, Sendable {
    public static let storageKey = "com.plozz.hdmiAudioPassthrough"
    public static let off = Self(formats: [])
    public static let standard = Self(formats: [.ac3, .eac3, .dts])
    public static let includeLossless = Self(formats: Set(HDMIAudioFormat.allCases))
    public var formats: Set<HDMIAudioFormat> {
        didSet {
            if !formats.contains(.dtsHD) { usesEightChannelDTSHD = false }
            if !supportsDialnorm { ignoresDialnorm = false }
        }
    }
    public private(set) var usesEightChannelDTSHD = false
    public private(set) var ignoresDialnorm = false
    public var supportsDialnorm: Bool { formats.contains(.ac3) || formats.contains(.eac3) }

    public mutating func setIgnoresDialnorm(_ enabled: Bool) {
        ignoresDialnorm = enabled && supportsDialnorm
    }

    public mutating func setEightChannelDTSHD(_ enabled: Bool) {
        usesEightChannelDTSHD = enabled && formats.contains(.dtsHD)
    }

    public func isSelected(_ sample: HDMIAudioSample) -> Bool {
        guard let format = sample.passthroughFormat, sample != .height, formats.contains(format) else { return false }
        return format != .dtsHD || usesEightChannelDTSHD == (sample == .dtsHDHighBitRate)
    }

    public mutating func applyTestChoice(_ sample: HDMIAudioSample, enabled: Bool) {
        guard let format = sample.passthroughFormat, sample != .height else { return }
        if enabled {
            formats.insert(format)
            if format == .dtsHD { setEightChannelDTSHD(sample == .dtsHDHighBitRate) }
        } else if isSelected(sample) {
            formats.remove(format)
        }
    }

    public init(formats: Set<HDMIAudioFormat>) { self.formats = formats }

    public init?(rawValue: String) {
        switch rawValue {
        case "off": self = .off
        case "standard": self = .standard
        case "includeLossless": self = .includeLossless
        default:
            var names = rawValue.components(separatedBy: ",")
            let override = names.last == "ignore-dialnorm"
            if override { names.removeLast() }
            let formats = Set(names.compactMap { $0 == "DTS-HD-HBR" ? .dtsHD : HDMIAudioFormat(rawValue: $0) })
            guard !formats.isEmpty, formats.count == names.count else { return nil }
            self.init(formats: formats)
            setEightChannelDTSHD(names.contains("DTS-HD-HBR"))
            guard !override || supportsDialnorm else { return nil }
            setIgnoresDialnorm(override)
        }
    }

    public var rawValue: String {
        if formats.isEmpty { return "off" }
        if !ignoresDialnorm, formats == Self.standard.formats { return "standard" }
        if !ignoresDialnorm, formats == Self.includeLossless.formats && !usesEightChannelDTSHD { return "includeLossless" }
        let names = HDMIAudioFormat.allCases.filter(formats.contains).map {
            $0 == .dtsHD && usesEightChannelDTSHD ? "DTS-HD-HBR" : $0.rawValue
        }.joined(separator: ",")
        return ignoresDialnorm ? names + ",ignore-dialnorm" : names
    }

    public static func load(defaults: UserDefaults = .standard) -> Self {
        guard let value = defaults.object(forKey: storageKey) else { return .off }
        guard let raw = value as? String, let mode = Self(rawValue: raw) else {
            Logger(subsystem: "com.plozz.app", category: "settings")
                .error("Invalid HDMI passthrough preference; leaving passthrough off")
            return .off
        }
        return mode
    }
}

@MainActor
public protocol HDMIAudioTestPlaying: AnyObject {
    func play(_ sample: HDMIAudioSample, progress: @escaping @MainActor (TimeInterval) -> Void) async throws
    func stop()
}

public enum HDMIAudioTestError: Error {
    case noHDMI, unavailable, noSample, interrupted
}
#endif

/// Output compatibility belongs to this device, not a profile or synced server.
public struct LosslessAudioSettingsStore {
    public static let storageKey = "com.plozz.losslessSurround"
    public static let defaultEnabled = true
    private static let logger = Logger(subsystem: "com.plozz.app", category: "settings")
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> Bool {
        guard let stored = defaults.object(forKey: Self.storageKey) else { return Self.defaultEnabled }
        guard let enabled = stored as? Bool else {
            Self.logger.error("Invalid lossless surround preference; using the default")
            return Self.defaultEnabled
        }
        return enabled
    }

    public func save(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.storageKey)
    }
}
