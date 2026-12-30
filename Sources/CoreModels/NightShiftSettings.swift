import Foundation

// MARK: - Warmth

public enum NightShiftWarmth: String, CaseIterable, Identifiable, Codable, Sendable {
    case none
    case light
    case warm
    case warmer
    case warmest
    case onFire

    public var id: String { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .none: return "None"
        case .light: return "Kinda Warm"
        case .warm: return "Warm"
        case .warmer: return "Toasty"
        case .warmest: return "Roasting"
        case .onFire: return "On Fire"
        }
    }

    public var peakOpacity: Double {
        switch self {
        case .none: return 0.0
        case .light: return 0.30
        case .warm: return 0.55
        case .warmer: return 0.80
        case .warmest: return 0.95
        case .onFire: return 1.0
        }
    }

    public var greenKill: Double {
        switch self {
        case .none: return 0.0
        case .light: return 0.50
        case .warm: return 0.50
        case .warmer: return 0.65
        case .warmest: return 0.70
        case .onFire: return 1.0
        }
    }
}

// MARK: - Dimness

public enum NightShiftDimness: String, CaseIterable, Identifiable, Codable, Sendable {
    case none
    case subtle
    case medium
    case strong
    case intense
    case max

    public var id: String { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .none: return "None"
        case .subtle: return "Low"
        case .medium: return "Sorta Dark"
        case .strong: return "Dark"
        case .intense: return "Squinting"
        case .max: return "Can't See"
        }
    }

    public var peakOpacity: Double {
        switch self {
        case .none: return 0.0
        case .subtle: return 0.38
        case .medium: return 0.55
        case .strong: return 0.72
        case .intense: return 0.84
        case .max: return 0.90
        }
    }
}

// MARK: - Schedule mode

public enum NightShiftScheduleMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case solar
    case manual
    case alwaysOn

    public var id: String { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .solar: return "Auto"
        case .manual: return "Manual"
        case .alwaysOn: return "Always On"
        }
    }
}

// MARK: - Channel scalars

public struct NightShiftChannelScalars: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let identity = NightShiftChannelScalars(red: 1, green: 1, blue: 1)
}
