import CoreNetworking
import Foundation

public enum LiveTVLink: Equatable, Sendable {
    case open
    case search(String)
    case watch(channelID: String)
    case smartGuide(id: String)
    case myChannels

    public static let scheme = "plozz"
    public static let host = "livetv"
    static let maximumTextLength = 512

    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, url.host?.lowercased() == Self.host,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let segments = components.path.split(separator: "/").map { $0.lowercased() }
        guard segments.count <= 1 else { return nil }
        func value(_ name: String) -> String? {
            let values = (components.queryItems ?? []).filter { $0.name == name }
            guard values.count == 1, let raw = values[0].value else { return nil }
            let text = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumTextLength))
            return text.isEmpty ? nil : text
        }
        switch segments.first ?? "open" {
        case "open": self = .open
        case "search":
            guard let query = value("q") else { return nil }
            self = .search(query)
        case "watch":
            guard let id = value("channel") else { return nil }
            self = .watch(channelID: id)
        case "smart-guide":
            guard let id = value("id") else { return nil }
            self = .smartGuide(id: id)
        case "my-channels": self = .myChannels
        default: return nil
        }
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        switch self {
        case .open: components.path = "/open"
        case let .search(query):
            components.path = "/search"
            components.queryItems = [URLQueryItem(name: "q", value: query)]
        case let .watch(channelID):
            components.path = "/watch"
            components.queryItems = [URLQueryItem(name: "channel", value: channelID)]
        case let .smartGuide(id):
            components.path = "/smart-guide"
            components.queryItems = [URLQueryItem(name: "id", value: id)]
        case .myChannels: components.path = "/my-channels"
        }
        return components.url ?? URL(string: "plozz://livetv/open")!
    }

    public var logName: String {
        switch self {
        case .open: "open"
        case .search: "search"
        case .watch: "watch"
        case .smartGuide: "smart-guide"
        case .myChannels: "my-channels"
        }
    }
}

public struct LiveTVSiriSnapshot: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Hashable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public var profileID: String?
    public var channels: [Item]
    public var smartGuides: [Item]

    public static let maximumChannels = 400

    public init(profileID: String? = nil, channels: [Item], smartGuides: [Item]) {
        self.profileID = profileID
        self.channels = Array(channels.prefix(Self.maximumChannels))
        self.smartGuides = smartGuides
    }

    public init(
        profileID: String? = nil, channels: [(id: String, name: String)], favoriteIDs: Set<String>, smartGuides: [(id: String, name: String)]
    ) {
        var seen = Set<String>()
        let ordered = channels.filter { favoriteIDs.contains($0.id) } + channels.filter { !favoriteIDs.contains($0.id) }
        let items = ordered.compactMap { channel -> Item? in
            let name = channel.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(channel.id).inserted else { return nil }
            return Item(id: channel.id, name: name)
        }
        self.init(
            profileID: profileID, channels: items,
            smartGuides: smartGuides.compactMap { guide in
                let name = guide.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return name.isEmpty ? nil : Item(id: guide.id, name: name)
            }
        )
    }

    public static let empty = LiveTVSiriSnapshot(channels: [], smartGuides: [])

    public static func matching(_ text: String, in items: [Item]) -> [Item] {
        for reading in LiveTVSearchPhrase(text).readings {
            let words = Self.words(reading)
            guard !words.isEmpty else { continue }
            let joined = words.joined(separator: " ")
            var exact: [Item] = []
            var prefix: [Item] = []
            var contains: [Item] = []
            for item in items {
                let name = Self.words(item.name)
                let nameJoined = name.joined(separator: " ")
                if nameJoined == joined { exact.append(item) }
                else if nameJoined.hasPrefix(joined) { prefix.append(item) }
                else if words.allSatisfy({ word in name.contains { $0.hasPrefix(word) } }) { contains.append(item) }
            }
            let found = exact + prefix + contains
            if !found.isEmpty { return found }
        }
        return []
    }

    public static let appNames: Set<String> = ["plozz", "plause", "plohz", "plahz"]
    static let buildNames: Set<String> = ["beta"]

    public static func searchTerm(_ said: String) -> String {
        var words = said.split(whereSeparator: \.isWhitespace).map(String.init)
        func folded(_ word: String) -> String { Self.words(word).joined() }
        if let first = words.first, appNames.contains(folded(first)) {
            words.removeFirst()
            if let next = words.first, buildNames.contains(folded(next)) { words.removeFirst() }
            if let next = words.first, folded(next) == "for" { words.removeFirst() }
        }
        if words.count == 1, appNames.contains(folded(words[0])) { words.removeAll() }
        return words.joined(separator: " ")
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}

public enum LiveTVSiriSnapshotStore {
    @MainActor public static var didSave: (@MainActor () -> Void)?

    @MainActor public static var activeProfileID: @MainActor () -> String? = { nil }

    public static var fileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("LiveTVSiriSnapshot.json", isDirectory: false)
    }

    public static func load(from url: URL? = fileURL) -> LiveTVSiriSnapshot {
        guard let url, let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(LiveTVSiriSnapshot.self, from: data) else { return .empty }
        return snapshot
    }

    public static func loadForActiveProfile(from url: URL? = fileURL) async -> LiveTVSiriSnapshot {
        guard let profileID = await activeProfileID() else { return .empty }
        let snapshot = load(from: url)
        return snapshot.profileID == profileID ? snapshot : .empty
    }

    public static func clear(at url: URL? = fileURL) {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) }
        catch { PlozzLog.app.error("LIVE_TV event=siriSnapshot result=clearFailed") }
    }

    @discardableResult
    public static func save(_ snapshot: LiveTVSiriSnapshot, to url: URL? = fileURL) throws -> Bool {
        guard let url else { return false }
        guard load(from: url) != snapshot else { return false }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        return true
    }
}
