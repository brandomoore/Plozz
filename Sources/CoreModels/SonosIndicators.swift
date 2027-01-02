import Foundation
import Observation
import OSLog

public struct SonosSpeaker: Codable, Hashable, Sendable {
    public let address: String
    public let id: String
    public let room: String
    public let modelName: String?

    public init(address: String, id: String, room: String, modelName: String? = nil) {
        self.address = address
        self.id = id
        self.room = room
        self.modelName = modelName
    }
}

public struct SonosIndicators: Codable, Hashable, Sendable {
    public var speaker: SonosSpeaker?
    public var showVolume = false
    public var showFormat = false

    public init() {}

    public var monitoredSpeaker: SonosSpeaker? {
        showVolume || showFormat ? speaker : nil
    }
}

@MainActor
@Observable
public final class SonosIndicatorSettings {
    public static let shared = SonosIndicatorSettings()
    private static let key = "com.plozz.deviceSonosIndicators"
    private static let logger = Logger(subsystem: "com.plozz.app", category: "settings")
    private let defaults: UserDefaults

    public var indicators = SonosIndicators() {
        didSet {
            do {
                defaults.set(try JSONEncoder().encode(indicators), forKey: Self.key)
            } catch {
                Self.logger.error("Unable to save Sonos indicators.")
            }
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key) {
            do {
                indicators = try JSONDecoder().decode(SonosIndicators.self, from: data)
            } catch {
                Self.logger.error("Unable to load Sonos indicators; leaving them off.")
            }
        }
    }
}
