import Foundation
import CoreModels

enum ShareMediaParser {
    /// Bump this when classification rules or derived keys change so unchanged files are
    /// reclassified too.
    static let classifierVersion = 19

    /// Bump this for newly recognized sidecars or ID namespaces so existing folders are
    /// rescanned without forcing external enrichment.
    static let localInventoryVersion = 4

    static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "mts",
        "wmv", "mpg", "mpeg", "flv", "ogv", "3gp", "iso",
    ]

    static func isVideoFile(_ name: String) -> Bool {
        videoExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func isExternalLinkFile(_ name: String) -> Bool {
        (name as NSString).pathExtension.lowercased() == "strmlnk"
    }

    static func isLibraryMediaFile(_ name: String) -> Bool {
        isVideoFile(name) || isExternalLinkFile(name)
    }

    static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt"]

    static func isSubtitleFile(_ name: String) -> Bool {
        subtitleExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    struct Sidecar: Equatable {
        var stem: String
        var discClipID: String?
        var language: String?
        var isForced: Bool
        var isSDH: Bool
        var ext: String
    }

    private static let sidecarFlagTokens: Set<String> = [
        "forced", "foreign", "sdh", "hi", "cc", "hoh", "full", "default"
    ]

    static func parseSidecar(_ name: String) -> Sidecar? {
        let ns = name as NSString
        let ext = ns.pathExtension.lowercased()
        guard subtitleExtensions.contains(ext) else { return nil }
        let base = ns.deletingPathExtension
        var tokens = base.split(separator: ".").map(String.init)
        guard !tokens.isEmpty else { return nil }

        var language: String?
        var isForced = false
        var isSDH = false
        var hasHI = false
        while tokens.count > 1 {
            let token = tokens[tokens.count - 1]
            let lower = token.lowercased()
            if sidecarFlagTokens.contains(lower) {
                if lower == "forced" || lower == "foreign" { isForced = true }
                if lower == "hi" { hasHI = true }
                if lower == "sdh" || lower == "cc" || lower == "hoh" { isSDH = true }
                tokens.removeLast()
                continue
            }
            if language == nil, let code = normalizedSubtitleLanguage(lower) {
                language = code
                tokens.removeLast()
                continue
            }
            break
        }
        if hasHI {
            if language == nil { language = "hi" }
            else { isSDH = true }
        }
        let stem = tokens.joined(separator: ".")
        return Sidecar(stem: stem, language: language, isForced: isForced, isSDH: isSDH, ext: ext)
    }

    static func videoStem(_ name: String) -> String {
        (name as NSString).deletingPathExtension
    }

    private static func normalizedSubtitleLanguage(_ token: String) -> String? {
        if let match = SubtitleLanguageCatalog.languages.first(where: { $0.name.lowercased() == token }) {
            return match.code
        }
        guard token.count == 2 || token.count == 3 else { return nil }
        guard let normalized = LanguageMatch.normalized(token) else { return nil }
        let isKnown = SubtitleLanguageCatalog.languages.contains { $0.code == normalized }
        let looksLikeCode = token.allSatisfy { $0.isLetter }
        return (isKnown || (looksLikeCode && normalized.count == 2)) ? normalized : nil
    }

    struct Episode: Equatable {
        var series: String
        var season: Int
        var episode: Int
        var title: String?  // l10n:content — episode title parsed from filename
        var year: Int?
        var identityYear: Int?
        var providerTag: String?
    }

    struct Movie: Equatable {
        var title: String  // l10n:content — media title parsed from filename
        var year: Int?
    }

    // Keep digit boundaries on both sides of NxM or the regex can match part of a resolution
    // like 1920x1080 as an episode.
    private static let episodePatterns: [NSRegularExpression] = {
        let raw = [
            #"[sS](\d{1,2})[\s._-]*[eE](\d{1,3})"#,
            #"(?i)(?<![\p{L}\d])se(\d{1,2})[\s._-]*ep(\d{1,3})(?!\d)"#,
            #"(?<![0-9])(\d{1,2})x(\d{1,3})(?![0-9])"#,
            #"[sS]eason[\s._-]*(\d{1,2})[\s._-]*[eE]pisode[\s._-]*(\d{1,3})"#,
        ]
        return raw.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    private static let yearPattern = try! NSRegularExpression(pattern: #"(?<![0-9])(19|20)\d{2}(?![0-9xXpiPI])"#)

    static func classify(fileName: String, parentFolder: String?) -> Kind {
        let stem = (fileName as NSString).deletingPathExtension
        if let ep = parseEpisode(stem: stem, parentFolder: parentFolder) {
            return .episode(resolveSeries(ep, showFolder: parentFolder))
        }
        return .movie(parseMovie(stem: stem, parentFolder: parentFolder))
    }

    static func classify(relPath: String) -> Kind {
        let relPath = ShareBluRayFolder.classificationPath(relPath)
        let comps = relPath.split(separator: "/").map(String.init)
        guard let fileName = comps.last else {
            return .movie(Movie(title: relPath, year: nil))
        }
        let stem = (fileName as NSString).deletingPathExtension
        let ancestors = Array(comps.dropLast())            // folders, root-first
        let showHint = seriesHintFolder(fromAncestors: ancestors)
        let showFolder = authoritativeShowFolder(fromAncestors: ancestors)
        let providerTag = embeddedProviderTag(relPath: relPath)
        let nestedSubShow = nestedSubShowPresent(ancestors: ancestors, showFolder: showFolder)

        if let ep = parseEpisode(stem: stem, parentFolder: showHint) {
            let folder = showFolder ?? datedEpisodeFolder(ancestors.last, episodeSeries: ep.series)
            return .episode(resolveSeries(ep, showFolder: folder, providerTag: providerTag,
                                          allowNestedSubShow: nestedSubShow))
        }

        let seasonAncestor = ancestors.last(where: isSeasonFolder)
        let context = libraryContext(ancestors)
        if seasonAncestor != nil || context == .seriesLibrary {
            if let ep = parseBareEpisode(stem: stem, seasonFolder: seasonAncestor, showFolder: showHint) {
                if seasonAncestor == nil {
                    let fileMovie = parseMovie(stem: stem, parentFolder: nil)
                    if fileMovie.year != nil,
                       fileMovie.title.unicodeScalars.contains(where: CharacterSet.letters.contains),
                       title(fileMovie.title, containsStandaloneNumber: ep.episode) {
                        return .movie(fileMovie)
                    }
                }
                if seasonAncestor == nil,
                   let parent = ancestors.last,
                   yearBearingMovieFolder(parent, containsTitleNumber: ep.episode) {
                    return .movie(parseMovie(stem: stem, parentFolder: parent))
                }
                return .episode(resolveSeries(ep, showFolder: showFolder, providerTag: providerTag,
                                              allowNestedSubShow: nestedSubShow))
            }
        }

        return .movie(parseMovie(stem: stem, parentFolder: ancestors.last))
    }

    /// Relative paths lose the selected root's classification hints. Restore the root only for
    /// parsing, never as part of the item ID.
    static func classify(
        relPath: String,
        configuration: MediaShareLibraryConfiguration?
    ) -> Kind? {
        let relPath = ShareBluRayFolder.classificationPath(relPath)
        guard let configuration else { return classify(relPath: relPath) }
        switch configuration.contentType {
        case .personalVideos:
            return nil
        case .movies:
            let components = relPath.split(separator: "/").map(String.init)
            guard let fileName = components.last else { return nil }
            let stem = (fileName as NSString).deletingPathExtension
            return .movie(parseMovie(stem: stem, parentFolder: components.dropLast().last))
        case .tvShows:
            let contextual = "TV Shows/\(relPath)"
            guard case .episode(let episode) = classify(relPath: contextual) else {
                return nil
            }
            return .episode(episode)
        case .automatic, .anime:
            if configuration.usesAnimeMetadata {
                return classify(relPath: "Anime/\(relPath)")
            }
            return classify(relPath: relPath)
        }
    }

    static let embeddedProviderSources = ["tvdb", "tmdb", "imdb", "anidb", "tvmaze", "anilist"]
    static let conflictingExplicitIDMarker = ShareExplicitIDPolicy.conflictMarker
    private static let providerIDPattern = try! NSRegularExpression(
        pattern: #"[\[{(]\s*("# + embeddedProviderSources.joined(separator: "|")
            + #")(?:id)?[-_=:]?\s*(tt\d+|\d+)\s*[\]})]"#,
        options: [.caseInsensitive]
    )

    static func embeddedProviderIDs(relPath: String) -> [String: String] {
        var found: [String: String] = [:]
        let ns = relPath as NSString
        for match in providerIDPattern.matches(in: relPath, range: NSRange(location: 0, length: ns.length)) {
            let source = ns.substring(with: match.range(at: 1)).lowercased()
            let id = ns.substring(with: match.range(at: 2)).lowercased()
            found[source] = found[source].map { $0 == id ? id : conflictingExplicitIDMarker } ?? id
        }
        return found
    }

    /// This tag determines series grouping. Adding a provider namespace must not change the tag
    /// selected for existing paths.
    static func embeddedProviderTag(relPath: String) -> String? {
        let found = embeddedProviderIDs(relPath: relPath)
        for src in embeddedProviderSources {
            if let value = found[src],
               let canonical = canonicalExplicitID(namespace: src, value: value) {
                return "\(canonical.namespace)-\(canonical.value)"
            }
        }
        return nil
    }

    static func canonicalExplicitID(namespace rawNamespace: String, value rawValue: String) -> (namespace: String, value: String)? {
        ShareExplicitIDPolicy.canonicalize(namespace: rawNamespace, value: rawValue)
    }

    static func canonicalProviderNamespace(_ raw: String) -> String {
        ShareExplicitIDPolicy.canonicalNamespace(raw)
    }

    private static func resolveSeries(_ ep: Episode, showFolder: String?, providerTag: String? = nil,
                                     allowNestedSubShow: Bool = false) -> Episode {
        var ep = ep
        let folder = showFolder.map(normalizeSeriesTitleAndYear)
        let folderTitle = folder?.title ?? ""
        let fileTitle = ep.series   // filename-derived, already normalized in parse
        if allowNestedSubShow, !fileTitle.isEmpty,
           titleStrictlyExtends(fileTitle, base: folderTitle) {
            ep.series = fileTitle
        } else if !folderTitle.isEmpty {
            ep.series = folderTitle
        } else if ep.series.isEmpty {
            ep.series = "Unknown"
        }
        if ep.series == folderTitle, let folderYear = folder?.year {
            ep.identityYear = folderYear
            ep.year = folderYear
        }
        ep.providerTag = providerTag
        return ep
    }

    static func titleStrictlyExtends(_ title: String, base: String) -> Bool {  // l10n:content — compares parsed filename titles, not user-facing prose
        let a = seriesMatchKey(title)
        let b = seriesMatchKey(base)
        guard !b.isEmpty, a != b, a.hasPrefix(b + " ") else { return false }
        let suffix = String(a.dropFirst(b.count + 1))
        return suffix.split(separator: " ").map(String.init).contains { token in
            token.count >= 2
                && token.allSatisfy { $0.isLetter }
                && !isYearToken(token)
                && !isSeasonToken(token)
                && !seriesTitleStopTokens.contains(token)
        }
    }

    private static func seriesMatchKey(_ raw: String) -> String {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let mapped = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(mapped).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    /// Check only the show folder's immediate child for a spinoff. Release folders below a
    /// season can contain variant titles for the same show.
    static func nestedSubShowPresent(ancestors: [String], showFolder: String?) -> Bool {
        guard let showFolder, let idx = ancestors.firstIndex(of: showFolder), idx + 1 < ancestors.count else {
            return false
        }
        let child = ancestors[idx + 1]
        return !isSeasonFolder(child) && !isLibraryRootName(child)
    }

    static func isLibraryRootName(_ name: String) -> Bool {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        return seriesLibraryNames.contains(n) || movieLibraryNames.contains(n)
    }

    static func authoritativeShowFolder(fromAncestors ancestors: [String]) -> String? {
        if let seasonIdx = ancestors.firstIndex(where: isSeasonFolder), seasonIdx >= 1 {
            var idx = seasonIdx - 1
            while idx > 0, isSeasonFolder(ancestors[idx]) { idx -= 1 }
            let candidate = ancestors[idx]
            if !isSeasonFolder(candidate), !isLibraryRootName(candidate) {
                return candidate
            }
        }
        if let rootIdx = ancestors.firstIndex(where: isLibraryRootName),
           rootIdx + 1 < ancestors.count {
            let candidate = ancestors[rootIdx + 1]
            if !isSeasonFolder(candidate), !isLibraryRootName(candidate) {
                return candidate
            }
        }
        return nil
    }

    static func datedEpisodeFolder(_ folder: String?, episodeSeries: String) -> String? {
        guard let folder else { return nil }
        let name = normalizeSeriesTitleAndYear(folder)
        guard name.year != nil, !name.title.isEmpty,
              episodeSeries.isEmpty || seriesMatchKey(name.title) == seriesMatchKey(episodeSeries)
        else { return nil }
        return folder
    }

    enum Kind: Equatable {
        case movie(Movie)
        case episode(Episode)
    }

    static func filenameSeriesTitle(relPath: String) -> String? {
        let comps = relPath.split(separator: "/").map(String.init)
        guard let fileName = comps.last else { return nil }
        let stem = (fileName as NSString).deletingPathExtension
        let series: String
        if let ep = parseEpisode(stem: stem, parentFolder: nil) {
            series = ep.series
        } else if let ep = parseBareEpisode(stem: stem, seasonFolder: nil, showFolder: nil) {
            series = ep.series
        } else {
            return nil
        }
        let trimmed = series.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Folder context

    enum PathContext: Equatable { case seriesLibrary, movieLibrary, unknown }

    private static let seriesLibraryNames: Set<String> = [
        "tv", "tvshows", "tv shows", "tv-shows", "shows", "series", "tv series",
        "anime", "animes", "anime tv", "anime series", "cartoons",
    ]

    private static let movieLibraryNames: Set<String> = [
        "movies", "movie", "films", "film", "cinema", "4k movies", "uhd movies",
        "anime movies", "anime films", "anime movie",
    ]

    static func libraryContext(_ ancestors: [String]) -> PathContext {
        for folder in ancestors {
            let name = folder.lowercased().trimmingCharacters(in: .whitespaces)
            if movieLibraryNames.contains(name) { return .movieLibrary }
            if seriesLibraryNames.contains(name) { return .seriesLibrary }
        }
        return .unknown
    }

    private static func yearBearingMovieFolder(_ folder: String, containsTitleNumber number: Int) -> Bool {
        guard let parsed = movieFolderIdentity(folder) else { return false }
        return title(parsed.title, containsStandaloneNumber: number)
    }

    private static func title(_ title: String, containsStandaloneNumber number: Int) -> Bool {  // l10n:content — inspects a parsed filename title, not user-facing prose
        title.components(separatedBy: CharacterSet.decimalDigits.inverted)
            .compactMap(Int.init)
            .contains(number)
    }

    private static func movieFolderIdentity(_ folder: String) -> Movie? {
        let movie = movieName(folder)
        guard movie.year != nil, movie.title.unicodeScalars.contains(where: CharacterSet.letters.contains)
        else { return nil }
        return movie
    }

    // MARK: - Episode

    static func parseEpisode(stem: String, parentFolder: String?) -> Episode? {
        let ns = stem as NSString
        let full = NSRange(location: 0, length: ns.length)
        for regex in episodePatterns {
            guard let m = regex.firstMatch(in: stem, range: full), m.numberOfRanges >= 3,
                  let season = Int(ns.substring(with: m.range(at: 1))),
                  let episode = Int(ns.substring(with: m.range(at: 2))) else { continue }

            let before = ns.substring(to: m.range.location)
            let normalized = normalizeSeriesTitleAndYear(before)
            let series = normalized.title

            let afterStart = m.range.location + m.range.length
            let after = afterStart < ns.length ? ns.substring(from: afterStart) : ""
            let title = episodeTitle(from: after)

            let year = normalized.year ?? leadingYear(in: after)

            return Episode(series: series, season: season, episode: episode,
                           title: title, year: year, identityYear: normalized.year)
        }
        return nil
    }

    // MARK: - Bare episode numbers (only trusted in a TV/anime folder context)

    private static let numberedEpisodePrefix = try! NSRegularExpression(
        pattern: #"^(?:(\d{1,2})[.-]|(?:episode|ep)\s+)?(\d{1,3})(?:\s+(.+)|$)"#, options: [.caseInsensitive]
    )

    static func parseBareEpisode(stem: String, seasonFolder: String?, showFolder: String?) -> Episode? {
        let folderSeason = seasonNumber(fromFolder: seasonFolder)
        let ns = stem as NSString
        if let m = numberedEpisodePrefix.firstMatch(in: stem, range: NSRange(location: 0, length: ns.length)),
           let episode = Int(ns.substring(with: m.range(at: 2))), episode > 0 {
            let prefixSeason = m.range(at: 1).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: 1)))
            if let season = prefixSeason ?? folderSeason,
               prefixSeason == nil || folderSeason == nil || prefixSeason == folderSeason {
                let show = seriesMatchKey(normalizeSeriesTitle(showFolder ?? ""))
                if show.isEmpty || !seriesMatchKey(stem).hasPrefix(show + " ") {
                    let tail = m.range(at: 3).location == NSNotFound ? "" : ns.substring(with: m.range(at: 3))
                    return Episode(series: "", season: season, episode: episode, title: episodeTitle(from: tail))
                }
            }
        }
        guard let (episode, before) = bareEpisodeNumber(fromStem: stem) else { return nil }
        let season = folderSeason ?? 1
        let normalized = normalizeSeriesTitleAndYear(before)
        return Episode(series: normalized.title, season: season, episode: episode,
                       title: nil, year: normalized.year, identityYear: normalized.year)
    }

    static func bareEpisodeNumber(fromStem stem: String) -> (episode: Int, before: String)? {
        let originalNS = stem as NSString
        let originalRange = NSRange(location: 0, length: originalNS.length)
        if let bracketed = try? NSRegularExpression(pattern: #"\[(\d{1,3})\]"#),
           let match = bracketed.matches(in: stem, range: originalRange).last,
           let number = Int(originalNS.substring(with: match.range(at: 1))),
           number > 0 {
            return (number, originalNS.substring(to: match.range.location))
        }

        var s = stem
        s = s.replacingOccurrences(of: #"[\[\(\{][^\]\)\}]*[\]\)\}]"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\b\d{3,4}\s*[xX]\s*\d{3,4}\b"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\b\d{3,4}[piPI]\b"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)\b(?:x26[45]|hevc|h ?26[45]|web[- ]?dl|webrip|bluray|hdtv|remux|aac|ddp?5? ?1?|4k|uhd|hdr|dv)\b"#,
                                    with: " ", options: .regularExpression)
        let ns = s as NSString
        let full = NSRange(location: 0, length: ns.length)

        for pattern in [#"(?i)\bep(?:isode)?[\s._-]*(\d{1,4})"#, #"(?i)\be(\d{1,4})\b"#, #"#(\d{1,4})"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            if let m = regex.matches(in: s, range: full).last, m.numberOfRanges >= 2,
               let n = Int(ns.substring(with: m.range(at: 1))), n > 0, n < 10_000 {
                return (n, ns.substring(to: m.range.location))
            }
        }

        guard let regex = try? NSRegularExpression(pattern: #"(?<![0-9])(\d{1,4})(?![0-9])"#),
              let m = regex.matches(in: s, range: full).last,
              let n = Int(ns.substring(with: m.range(at: 1))), n > 0, n < 10_000 else { return nil }
        return (n, ns.substring(to: m.range.location))
    }

    static func seasonNumber(fromFolder folder: String?) -> Int? {
        guard let folder else { return nil }
        let l = folder.lowercased().trimmingCharacters(in: .whitespaces)
        if l == "specials" || l == "special" { return 0 }
        let ns = l as NSString
        let full = NSRange(location: 0, length: ns.length)
        for pattern in [#"^(?:season|staffel|series)\s*0*(\d{1,3})$"#, #"^s0*(\d{1,3})$"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            if let m = regex.firstMatch(in: l, range: full), m.numberOfRanges >= 2 {
                return Int(ns.substring(with: m.range(at: 1)))
            }
        }
        return nil
    }

    static func isSeasonFolder(_ name: String) -> Bool {
        seasonNumber(fromFolder: name) != nil
    }

    static func seriesHintFolder(fromAncestors ancestors: [String]) -> String? {
        guard let parent = ancestors.last else { return nil }
        if isSeasonFolder(parent), ancestors.count >= 2 {
            return ancestors[ancestors.count - 2]
        }
        return parent
    }

    private static func episodeTitle(from raw: String) -> String? {
        let cleaned = clean(raw)
        guard !cleaned.isEmpty else { return nil }
        if let first = cleaned.split(separator: " ").first, isYearToken(first.lowercased()) {
            return nil
        }
        let extraTags: Set<String> = ["1080p", "720p", "2160p", "480p", "4k", "nf", "amzn", "dsnp", "hmax", "atvp"]
        var kept: [String] = []
        for word in cleaned.split(separator: " ").map(String.init) {
            let lower = word.lowercased()
            let dehyphenated = lower.replacingOccurrences(of: "-", with: "")
            if extraTags.contains(lower)
                || seriesTitleStopTokens.contains(lower)
                || seriesTitleStopTokens.contains(dehyphenated) { break }
            kept.append(word)
        }
        let meaningful = kept.filter { $0.count >= 2 && Int($0) == nil }
        guard !meaningful.isEmpty else { return nil }
        return kept.joined(separator: " ")
    }

    static func leadingYear(in raw: String) -> Int? {
        let cleaned = clean(raw)
        guard let first = cleaned.split(separator: " ").first, isYearToken(first.lowercased()) else { return nil }
        return Int(first)
    }

    // MARK: - Movie

    static func parseMovie(stem: String, parentFolder: String?) -> Movie {
        var movie = movieName(stem)
        if movie.title.isEmpty { movie.title = clean(parentFolder ?? "") }
        if movie.title.isEmpty { movie.title = stem }
        return movie
    }

    private static func movieName(_ name: String) -> Movie {
        let text = providerIDPattern.stringByReplacingMatches(
            in: name, range: NSRange(name.startIndex..., in: name), withTemplate: " "
        )
        let ns = text as NSString
        if let last = yearPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).last {
            let title = clean(ns.substring(to: last.range.location))
            if !title.isEmpty { return Movie(title: title, year: Int(ns.substring(with: last.range))) }
        }
        return Movie(title: clean(text), year: nil)
    }

    static func movieGrouping(relPath: String, parsedTitle: String, parsedYear: Int?) -> (title: String, year: Int?, part: String?) {
        let comps = relPath.split(separator: "/").map(String.init)
        let fileName = comps.last ?? relPath
        let ancestors = Array(comps.dropLast())

        var title = parsedTitle
        var year = parsedYear
        if let parent = ancestors.last {
            let name = parent.lowercased().trimmingCharacters(in: .whitespaces)
            let isRoot = seriesLibraryNames.contains(name) || movieLibraryNames.contains(name)
            if !isRoot, !isSeasonFolder(parent), let folder = movieFolderIdentity(parent) {
                title = folder.title
                year = folder.year
            }
        }
        return (title, year, stackedPartToken(fileName: fileName))
    }

    /// The player cannot concatenate parts, so grouping them as alternate versions would make
    /// each choice play only part of the movie.
    static func stackedPartToken(fileName: String) -> String? {
        let stem = (fileName as NSString).deletingPathExtension.lowercased()
        let ns = stem as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let regex = try? NSRegularExpression(pattern: #"\b(cd|dvd|disc|disk|part|pt)\s*0*(\d{1,2})\b"#),
              let m = regex.firstMatch(in: stem, range: full), m.numberOfRanges >= 3,
              let n = Int(ns.substring(with: m.range(at: 2))) else { return nil }
        let word = ns.substring(with: m.range(at: 1))
        return "\(word)\(n)"
    }

    // MARK: - Cleaning

    static func clean(_ raw: String) -> String {
        var s = raw
        s = s.replacingOccurrences(of: #"[\[\(\{][^\]\)\}]*[\]\)\}]"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\b\d{3,4}\s*[xX]\s*\d{3,4}\b"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\b\d{3,4}[piPI]\b"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: ".", with: " ")
             .replacingOccurrences(of: "_", with: " ")
        s = s.replacingOccurrences(of: " - ", with: " ")
        s = s.replacingOccurrences(of: #"[\[\]\(\)\{\}]"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: CharacterSet(charactersIn: " -"))
    }

    // MARK: - Series title normalization

    private static let seriesTitleStopTokens: Set<String> = [
        "cc", "sdh",
        "remix",
        "bluray", "brrip", "bdrip", "webrip", "webdl", "hdtv", "dvdrip",
        "dvdscr", "hdrip", "remux",
        "x264", "x265", "h264", "h265", "hevc", "xvid", "divx", "10bit", "8bit",
        "hdr", "hdr10", "sdr", "dv", "dovi", "hlg",
        "aac", "ac3", "eac3", "ddp", "dts", "truehd", "atmos", "flac",
    ]

    private static func isSeasonToken(_ lower: String) -> Bool {
        if lower == "season" || lower == "staffel" { return true }
        return lower.range(of: #"^s\d{1,2}$"#, options: .regularExpression) != nil
    }

    static func isYearToken(_ lower: String) -> Bool {
        lower.range(of: #"^(19|20)\d{2}$"#, options: .regularExpression) != nil
    }

    static func extractYear(_ raw: String) -> Int? {
        let deTagged = providerIDPattern.stringByReplacingMatches(
            in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: " "
        )
            .replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\{[^}]*\}"#, with: " ", options: .regularExpression)
        let ns = deTagged as NSString
        let full = NSRange(location: 0, length: ns.length)
        guard let match = yearPattern.matches(in: deTagged, range: full).last else { return nil }
        return Int(ns.substring(with: match.range))
    }

    static func normalizeSeriesTitleAndYear(_ raw: String) -> (title: String, year: Int?) {
        let year = extractYear(raw)
        let cleaned = clean(raw)
        guard !cleaned.isEmpty else { return ("", year) }
        var kept: [String] = []
        for word in cleaned.split(separator: " ").map(String.init) {
            if !kept.isEmpty {
                let lw = word.lowercased()
                if isYearToken(lw) || isSeasonToken(lw) || seriesTitleStopTokens.contains(lw) {
                    break
                }
            }
            kept.append(word)
        }
        let title = kept.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let isTitleToken = year.map { kept.contains(String($0)) } ?? false
        let hasAirDate = year != nil && raw.range(of: #"\b(?:19|20)\d{2}[-.]\d{2}[-.]\d{2}\b"#,
                                                  options: .regularExpression) != nil
        return (title, isTitleToken || hasAirDate ? nil : year)
    }

    static func normalizeSeriesTitle(_ raw: String) -> String {
        normalizeSeriesTitleAndYear(raw).title
    }
}
