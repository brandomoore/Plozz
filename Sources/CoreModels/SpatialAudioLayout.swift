public enum SpatialAudioLayout: String, CaseIterable, Codable, Sendable {
    case fiveOneTwo = "5.1.2"
    case fiveOneFour = "5.1.4"
    case sevenOneTwo = "7.1.2"
    case sevenOneFour = "7.1.4"
    case nineOneSix = "9.1.6"

    public static let `default`: Self = .nineOneSix

    public var supportsDTSXHeights: Bool {
        self == .sevenOneFour || self == .nineOneSix
    }
}
