import Foundation

public struct M3UPlaylistChannel: Codable, Sendable {
    public let id: String
    public let number: Int
    public let name: String
    public let category: String
    public let symbol: String
    public let accent: Int
    public let tagline: String
    public let logoURL: URL?
    public let streamURL: URL?
    public let logoNeedsDarkBackground: Bool
    public let guideID: String?
    public let guideName: String?
    public let httpHeaders: [String: String]
    public let language: String?
    public let country: String?
    public let groups: [String]
    public internal(set) var replayTemplate: M3UReplayTemplate? = nil

    // Raw replay templates belong only in the encrypted source catalog, never in serialized
    // channel metadata.
    private enum CodingKeys: String, CodingKey {
        case id, number, name, category, symbol, accent, tagline, logoURL, streamURL, logoNeedsDarkBackground
        case guideID, guideName, httpHeaders, language, country, groups
    }
}
