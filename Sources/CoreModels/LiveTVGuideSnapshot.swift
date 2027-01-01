import Foundation

public enum LiveTVGuideSnapshot {
    public static let schemaVersion = 1
    public static var auditDirectory: URL? {
        #if os(tvOS)
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        #else
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        #endif
    }

    public static let directoryName = "live-tv-snapshot"
    public static let manifestFileName = "manifest.json"
    public static let channelsFileName = "channels.jsonl"
    public static let guideFileName = "guide.jsonl"
    public static let guideWindow: TimeInterval = 48 * 3_600

    public struct Manifest: Codable, Equatable, Sendable {
        public var schemaVersion: Int
        public var capturedAt: Date
        public var sourceKind: String
        public var channelCount: Int
        public var guideChannelCount: Int
        public var programmeCount: Int
        public var guideWindowStart: Date?
        public var guideWindowEnd: Date?
        public var truncated: Bool

        public init(
            schemaVersion: Int = LiveTVGuideSnapshot.schemaVersion, capturedAt: Date, sourceKind: String, channelCount: Int,
            guideChannelCount: Int = 0, programmeCount: Int = 0, guideWindowStart: Date? = nil, guideWindowEnd: Date? = nil,
            truncated: Bool = false
        ) {
            self.schemaVersion = schemaVersion
            self.capturedAt = capturedAt
            self.sourceKind = sourceKind
            self.channelCount = channelCount
            self.guideChannelCount = guideChannelCount
            self.programmeCount = programmeCount
            self.guideWindowStart = guideWindowStart
            self.guideWindowEnd = guideWindowEnd
            self.truncated = truncated
        }
    }

    public struct Channel: Codable, Equatable, Sendable {
        public var stableID: String
        public var number: String?
        public var name: String
        public var groups: [String]
        public var epgID: String?
        public var tvgName: String?
        public var country: String?
        public var kind: String
        public var isRadio: Bool
        public var isAdult: Bool

        public init(
            stableID: String, number: String?, name: String, groups: [String], epgID: String?, tvgName: String?, country: String?,
            kind: String, isRadio: Bool, isAdult: Bool
        ) {
            self.stableID = stableID
            self.number = number
            self.name = name
            self.groups = groups
            self.epgID = epgID
            self.tvgName = tvgName
            self.country = country
            self.kind = kind
            self.isRadio = isRadio
            self.isAdult = isAdult
        }
    }

    public struct GuideRecord: Codable, Equatable, Sendable {
        public var type: String
        public var id: String?
        public var displayNames: [String]?
        public var channel: String?
        public var start: Date?
        public var end: Date?
        public var title: String?
        public var subTitle: String?
        public var categories: [String]?
        public var quality: String?
        public var episode: String?

        public init(
            type: String, id: String? = nil, displayNames: [String]? = nil, channel: String? = nil, start: Date? = nil,
            end: Date? = nil, title: String? = nil, subTitle: String? = nil, categories: [String]? = nil, quality: String? = nil,
            episode: String? = nil
        ) {
            self.type = type
            self.id = id
            self.displayNames = displayNames
            self.channel = channel
            self.start = start
            self.end = end
            self.title = title
            self.subTitle = subTitle
            self.categories = categories
            self.quality = quality
            self.episode = episode
        }
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func decodeLines<Value: Decodable>(_ type: Value.Type, from text: String) throws -> [Value] {
        let decoder = makeDecoder()
        return try text.split(separator: "\n").map { try decoder.decode(Value.self, from: Data($0.utf8)) }
    }

    public static func clean(_ text: String) -> String {
        let lower = text.lowercased()
        guard lower.contains("://") || lower.contains("http") || lower.contains("www.") else { return text }
        return text.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
            let value = word.lowercased()
            return value.contains("://") || value.contains("http") || value.hasPrefix("www.") ? "[url]" : String(word)
        }.joined(separator: " ")
    }
}
