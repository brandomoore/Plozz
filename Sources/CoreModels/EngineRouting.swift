import Foundation

public enum PlaybackEngineKind: String, Codable, Sendable, Equatable, CaseIterable {
    case native
    case hybrid
    case plozzigen
}
