import Foundation
import os

public enum VideoUpscaling: String, CaseIterable, Codable, Sendable {
    case off
    case automatic
    case standard
    case animation

    public static let `default`: Self = .automatic

    public var title: LocalizedStringResource {
        switch self {
        case .off: "Off"
        case .automatic: "Automatic"
        case .standard: "Standard"
        case .animation: "Animation"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        do {
            let rawValue = try container.decode(String.self)
            if let selection = Self(rawValue: rawValue) {
                self = selection
                return
            }
        } catch is DecodingError {
        }
        Logger(subsystem: "com.plozz.app", category: "settings")
            .error("Invalid video upscaling preference; using Automatic")
        self = .default
    }
}

public enum PlaybackVideoUpscaling: Hashable, Sendable {
    case off
    case automatic(isAnimation: Bool)
    case standard
    case animation

    public init(_ preference: VideoUpscaling) {
        switch preference {
        case .off: self = .off
        case .automatic: self = .automatic(isAnimation: false)
        case .standard: self = .standard
        case .animation: self = .animation
        }
    }
}
