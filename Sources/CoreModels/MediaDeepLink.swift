import CryptoKit
import Foundation

/// Public video links. `p1.` reserves a versioned item-key namespace, separate
/// from the unversioned provider IDs historically written by Top Shelf.
public struct MediaDeepLink: Hashable, Sendable {
    public enum Locator: Hashable, Sendable {
        case item(String)
        case file([String])
    }

    public struct SeriesPart: Hashable, Sendable {
        public let season: Int
        public let episode: Int?
    }

    public enum Target: Hashable, Sendable {
        case exact(owner: String, locator: Locator, version: String?)
        case catalog(namespace: String, id: String, kind: MediaItemKind?, part: SeriesPart? = nil)
        // Internal App Intent handoff. The public URL parser never creates title actions.
        case spokenTitle(String, VideoAction)
    }

    public enum VideoAction: Hashable, Sendable {
        case play, trailer, addToWatchlist, removeFromWatchlist, reviewMissingSeasons
    }

    public static func spokenTitle(_ input: String, action: VideoAction) throws -> Self {
        let title = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.utf8.count <= 512 else { throw AppError.notFound }
        return Self(target: .spokenTitle(title, action), play: action == .play)
    }

    public var videoAction: VideoAction? {
        if case let .spokenTitle(_, action) = target { return action }
        return entityAction
    }

    /// Only an in-process, reauthorized entity can attach a write or trailer action.
    /// Parsing even the same public URL continues to produce an ordinary details link.
    public func selectingVideoAction(_ action: VideoAction, kind: MediaItemKind) throws -> Self {
        guard isExact else { throw AppError.notFound }
        return Self(target: target, play: action == .play, entityAction: action, entityKind: kind)
    }

    public let target: Target
    public let play: Bool
    private var entityAction: VideoAction? = nil
    public private(set) var entityKind: MediaItemKind? = nil
    public var isExact: Bool {
        if case .exact = target { return true }
        return false
    }

    public var specifiesVersion: Bool {
        if case .exact(_, _, .some) = target { return true }
        return false
    }

    public static func itemURL(accountID: String, itemID: String, versionID: String? = nil) -> URL? {
        guard !accountID.isEmpty, !itemID.isEmpty, itemID.utf8.count <= 4096 else { return nil }
        let owner = fingerprint(accountID)
        let body: String
        // A share's version ID is the file's relative path. Address the file
        // itself so regrouping editions cannot redirect this link to a sibling.
        let file = accountID.hasPrefix("share:") ? versionID : nil
        if let path = file ?? (itemID.hasPrefix("f:") ? String(itemID.dropFirst(2)) : nil) {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard (1...64).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
            body = "f." + parts.map { fileComponent(String($0), owner: owner) }.joined(separator: "~")
        } else {
            guard validItemID(itemID) else { return nil }
            body = "i." + encode(Data(itemID.utf8))
        }
        let version = versionID.map { "." + fingerprint($0) } ?? ""
        return URL(string: "plozz://item/p1.\(owner).\(body)\(version)")
    }

    public static func hasReservedRoute(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "plozz" else { return false }
        switch url.host?.lowercased() {
        case "tmdb", "imdb", "movie", "series": return true
        case "item":
            // Older scoped links carry an explicit account and/or action, and
            // must keep their interpretation even for an unusual server ID.
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).hasPrefix("p1.")
                && !query.contains { $0.name == "account" || $0.name == "action" }
        default: return false
        }
    }

    public static func parse(_ url: URL) -> Self? {
        guard hasReservedRoute(url), url.absoluteString.utf8.count <= 8192,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.percentEncodedQuery == nil || parts.percentEncodedQuery == "play",
              parts.percentEncodedPath.hasPrefix("/") else { return nil }
        let path = parts.percentEncodedPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        let target: Target
        switch parts.host?.lowercased() {
        case "item":
            guard path.count == 1 else { return nil }
            let fields = path[0].split(separator: ".", omittingEmptySubsequences: false)
            guard (4...5).contains(fields.count), fields[0] == "p1", validFingerprint(fields[1]),
                  fields.count == 4 || validFingerprint(fields[4]) else { return nil }
            let locator: Locator
            switch fields[2] {
            case "i":
                guard let data = decode(String(fields[3])), let id = String(data: data, encoding: .utf8),
                      validItemID(id), !id.hasPrefix("f:") else { return nil }
                locator = .item(id)
            case "f":
                let hashes = fields[3].split(separator: "~", omittingEmptySubsequences: false)
                guard (1...64).contains(hashes.count), hashes.allSatisfy(validFingerprint) else { return nil }
                locator = .file(hashes.map(String.init))
            default: return nil
            }
            target = .exact(owner: String(fields[1]), locator: locator, version: fields.count == 5 ? String(fields[4]) : nil)
        case "tmdb", "movie", "series":
            guard let last = path.last else { return nil }
            let kind: MediaItemKind?
            switch (parts.host?.lowercased(), path.count) {
            case ("movie", 1): kind = .movie
            case ("series", 1): kind = .series
            case ("tmdb", 1): kind = nil
            case ("tmdb", 2) where path[0] == "movie": kind = .movie
            case ("tmdb", 2) where path[0] == "tv" || path[0] == "series": kind = .series
            default: return nil
            }
            let numbers = last.split(separator: "-", omittingEmptySubsequences: false)
            guard let id = numbers.first, digits(id), id.first != "0", Int(id) != nil else { return nil }
            let part: SeriesPart?
            if numbers.count == 1 {
                part = nil
            } else {
                guard kind == .series, (2...3).contains(numbers.count),
                      digits(numbers[1]), let season = Int(numbers[1]) else { return nil }
                var episode: Int?
                if numbers.count == 3 {
                    guard digits(numbers[2]), let number = Int(numbers[2]), number > 0 else { return nil }
                    episode = number
                }
                part = SeriesPart(season: season, episode: episode)
            }
            target = .catalog(namespace: "tmdb", id: String(id), kind: kind, part: part)
        case "imdb":
            guard path.count == 1, path[0].hasPrefix("tt"), (7...16).contains(path[0].count - 2),
                  digits(path[0].dropFirst(2)) else { return nil }
            target = .catalog(namespace: "imdb", id: String(path[0]), kind: nil)
        default: return nil
        }
        return Self(target: target, play: parts.percentEncodedQuery == "play")
    }

    public static func fingerprint(_ value: String) -> String {
        encode(Data(SHA256.hash(data: Data(value.precomposedStringWithCanonicalMapping.utf8)).prefix(12)))
    }

    public static func fileComponent(_ name: String, owner: String) -> String {
        fingerprint(owner + "\u{0}" + name)
    }

    private static func validItemID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 4096 && id != "." && id != ".."
            && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "-_:.".unicodeScalars.contains($0) }
    }

    private static func validFingerprint(_ value: Substring) -> Bool {
        value.utf8.count == 16 && decode(String(value))?.count == 12
    }

    private static func digits(_ value: Substring) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func decode(_ value: String) -> Data? {
        let padded = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            + String(repeating: "=", count: (4 - value.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), encode(data) == value else { return nil }
        return data
    }
}

public extension MediaItemKind {
    var mediaLinkChoiceLabel: LocalizedStringResource? {
        switch self {
        case .movie: "Movie"
        case .series: "Series"
        case .season: "Season"
        case .episode: "Episode"
        default: nil
        }
    }
}

public extension MediaItem {
    /// A sparse detail refresh may reuse library membership only for the exact copy the link opened.
    func retainingLinkedLibrary(from opened: Self) -> Self {
        guard libraryID == nil, let owner = sourceAccountID, owner == opened.sourceAccountID,
              id == opened.id, kind == opened.kind else { return self }
        return taggingLibrary(opened.libraryID)
    }

    func pinningMediaLinkSource(_ accountID: String) -> Self {
        var item = self
        item.editionOpeningSource = .init(accountID: accountID, itemID: id)
        item.selectedSourceAccountID = accountID
        item.explicitSourceSelection = true
        item.explicitVersionSelection = selectedVersionID != nil
        return item
    }
}

/// A raw file must be found in the receiving viewer's live directory tree;
/// never treat bytes supplied by a link as a filesystem path.
public protocol MediaLinkFileProviding: MediaProvider {
    func linkedFile(components: [String], owner: String) async throws -> MediaItem
}
