import Foundation
import CoreModels

public enum CatalogLibrary: String, Sendable, CaseIterable {
    case movies
    case tv
    case anime
}

enum CatalogAssetKind: String, Sendable {
    case movie
    case episode
}

struct CatalogAsset: Sendable, Equatable {
    var relPath: String
    var basename: String
    var size: Int64
    var modifiedAt: Date
    var kind: CatalogAssetKind
    var library: CatalogLibrary
    var title: String  // l10n:content — media title parsed from filename/folder
    var year: Int?
    var seriesTitle: String?
    var seriesKey: String?
    var season: Int?
    var episode: Int?
    /// Watch state and Top Shelf use IDs derived from `movieKey`, so enrichment must not
    /// rewrite it.
    var movieKey: String?
    var movieTitleKey: String?
    var explicitProviderIDs: [String: String] = [:]
    var metadataRoot: String?
}

enum LocalSidecarKind: String, Sendable {
    case movieStem
    case movieGeneric
    case series
    case episodeStem
}

struct LocalSidecarCandidate: Sendable, Equatable {
    var relPath: String
    var parentDir: String
    var basename: String
    var kind: LocalSidecarKind
    var size: Int64
    var modifiedAt: Date
    var stableFileID: String?
    var strongETag: String?
    var changeToken: String?
    var associatedVideoRelPath: String?
}

enum ShareCatalogID {
    static let moviesLibrary = "share:lib:movies"
    static let tvLibrary = "share:lib:tv"
    static let animeLibrary = "share:lib:anime"

    static func library(_ lib: CatalogLibrary) -> String {
        switch lib {
        case .movies: return moviesLibrary
        case .tv: return tvLibrary
        case .anime: return animeLibrary
        }
    }

    static func catalogLibrary(forID id: String) -> CatalogLibrary? {
        switch id {
        case moviesLibrary: return .movies
        case tvLibrary: return .tv
        case animeLibrary: return .anime
        default: return nil
        }
    }

    static func file(_ relPath: String) -> String { "f:\(relPath)" }
    static func fileBrowserID(for containerID: String) -> String {
        "share:files:\(containerID)"
    }

    static func containerID(forFileBrowserID id: String) -> String? {
        let prefix = "share:files:"
        guard id.hasPrefix(prefix) else { return nil }
        let containerID = String(id.dropFirst(prefix.count))
        guard containerID == "share:root" || containerID.hasPrefix("d:") else { return nil }
        return containerID
    }

    static func fileBrowserEntry(_ item: MediaItem) -> MediaItem {
        var entry = item
        if item.kind == .folder {
            entry.id = fileBrowserID(for: item.id)
        } else if let path = relPath(forFileID: item.id) {
            entry.title = (path as NSString).lastPathComponent
            entry.kind = .video
            entry.allowsTitleBasedMetadataMatching = false
        }
        return entry
    }

    static func relPath(forFileID id: String) -> String? {
        id.hasPrefix("f:") ? String(id.dropFirst(2)) : nil
    }

    static func series(_ key: String) -> String { "series:\(key)" }
    static func isSeries(_ id: String) -> Bool { id.hasPrefix("series:") }
    static func seriesKey(forSeriesID id: String) -> String? {
        id.hasPrefix("series:") ? String(id.dropFirst("series:".count)) : nil
    }

    static func movie(_ key: String) -> String { "movie:\(key)" }
    static func isMovie(_ id: String) -> Bool { id.hasPrefix("movie:") }
    static func movieKey(forMovieID id: String) -> String? {
        id.hasPrefix("movie:") ? String(id.dropFirst("movie:".count)) : nil
    }

    static func movieKey(fromTitle title: String, year: Int?) -> String {  // l10n:content — media title used to derive a stable grouping key
        let base = seriesKey(fromTitle: title)
        let stem = base.isEmpty ? "untitled" : base
        if let year { return "\(stem)-\(year)" }
        return stem
    }

    static func sortTitle(from title: String) -> String {  // l10n:content — media title used to derive a sort key
        let words = title.split(whereSeparator: \.isWhitespace)
        let key = words.count > 1 && words[0].caseInsensitiveCompare("the") == .orderedSame
            ? words.dropFirst().joined(separator: " ") : title
        return MediaItemSortOrder.ignoringLeadingApostrophes(in: key.lowercased())
    }

    static func season(_ key: String, _ season: Int) -> String { "season:\(key):\(season)" }
    static func isSeason(_ id: String) -> Bool { id.hasPrefix("season:") }
    /// A saved series key can contain colons. Only the final colon separates the season number.
    static func seasonComponents(forSeasonID id: String) -> (seriesKey: String, season: Int)? {
        guard id.hasPrefix("season:") else { return nil }
        let body = String(id.dropFirst("season:".count))
        guard let sep = body.lastIndex(of: ":") else { return nil }
        let key = String(body[body.startIndex..<sep])
        let seasonStr = String(body[body.index(after: sep)...])
        guard let season = Int(seasonStr), !key.isEmpty else { return nil }
        return (key, season)
    }

    static func seriesKey(fromTitle title: String, providerTag: String?, year: Int? = nil) -> String {  // l10n:content — media title used to derive a stable grouping key
        let base = seriesKey(fromTitle: title)
        guard let tag = providerTag, !tag.isEmpty else { return year.map { "\(base)@\($0)" } ?? base }
        let safeTag = seriesKey(fromTitle: tag)   // normalize the tag to the same alphabet
        return safeTag.isEmpty ? base : "\(base)-\(safeTag)"
    }

    static func seriesIdentityYear(_ key: String) -> Int? {
        guard let separator = key.lastIndex(of: "@") else { return nil }
        return Int(key[key.index(after: separator)...])
    }

    static func seriesKey(fromTitle title: String) -> String {  // l10n:content — media title used to derive a stable grouping key
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let deapostrophed = folded.replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "\u{02BC}", with: "")
        let mapped = deapostrophed.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        var tokens = String(mapped)
            .split(separator: " ", omittingEmptySubsequences: true)
            .map(String.init)
        if tokens.count > 1, ["the", "a", "an"].contains(tokens[0]) {
            tokens.removeFirst()
        }
        return tokens.joined(separator: "-")
    }
}
