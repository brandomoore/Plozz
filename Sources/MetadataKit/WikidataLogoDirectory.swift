import CoreModels
import CoreNetworking
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct WikidataLogoEntry: Codable, Equatable, Hashable, Sendable {
    public let qid: String
    public let label: String
    public let altLabels: [String]
    public let file: String

    public init(qid: String, label: String, altLabels: [String], file: String) {
        self.qid = qid
        self.label = label
        self.altLabels = altLabels
        self.file = file
    }
}

public actor WikidataLogoDirectory {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, Int)

    public static let refreshInterval: TimeInterval = 30 * 24 * 60 * 60
    public static let requestSpacing: TimeInterval = 5
    public static let retryDelay: TimeInterval = 60
    static let version = 3
    static let maximumResponseBytes = 16 * 1_024 * 1_024
    static let endpoint = "https://query.wikidata.org/sparql"

    public static let countryItems: [String: String] = [
        "CA": "Q16", "US": "Q30", "GB": "Q145", "FR": "Q142", "DE": "Q183", "AT": "Q40", "ES": "Q29",
        "IT": "Q38", "NL": "Q55", "MX": "Q96", "BR": "Q155", "PL": "Q36", "AU": "Q408", "BE": "Q31",
        "CH": "Q39", "SE": "Q34", "NO": "Q20", "DK": "Q35", "FI": "Q33", "PT": "Q45", "TR": "Q43",
        "IE": "Q27", "NZ": "Q664", "IN": "Q668", "GR": "Q41", "CZ": "Q213", "AL": "Q222", "UA": "Q212"
    ]
    static let channelTypes = [
        "Q2001305", "Q141683", "Q1616075", "Q15265344", "Q1254874",
        "Q561068", "Q5009242", "Q92483361", "Q7309239", "Q5001853",
        "Q1787375", "Q2961812", "Q2961813"
    ]
    public static let renditionWidth = 704

    public static var userAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "Plozz/\(version) (https://github.com/brandomoore/Plozz)"
    }

    struct Group: Codable {
        var refreshedAt: Date
        var entries: [WikidataLogoEntry]
    }

    private struct Document: Codable {
        var version = WikidataLogoDirectory.version
        var groups: [String: Group] = [:]
        var licences: [String: String] = [:]
        var artists: [String: String]? = [:]
        var itemsCache: [String: WikidataLogoEntry]? = [:]
        var missingItems: [String: Date]? = [:]
    }

    private let fileURL: URL
    private let fetch: Fetch
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var document = Document()
    private var loaded = false
    private var nextRequestAt: Date?
    private var refreshes: [String: Task<Void, Never>] = [:]

    public init(
        fileURL: URL,
        fetch: @escaping Fetch = WikidataLogoDirectory.fetchRequest,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await LiveTVTimer.sleep(for: .seconds($0)) }
    ) {
        self.fileURL = fileURL
        self.fetch = fetch
        self.now = now
        self.sleep = sleep
    }

    public static func defaultFileURL() -> URL {
        let base = PlozzLocalStorage.baseDirectory()
        return base.appendingPathComponent("Plozz", isDirectory: true)
            .appendingPathComponent("WikidataLogos", isDirectory: true)
            .appendingPathComponent("directory.json")
    }

    public func channels(country: String) async -> [WikidataLogoEntry] {
        guard let item = Self.countryItems[country] else { return [] }
        return await entries(group: "country:\(item)", query: Self.channelQuery(countryItem: item))
    }

    private static func isValidQID(_ qid: String) -> Bool {
        guard qid.first == "Q", qid.count > 1 else { return false }
        return qid.dropFirst().utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    public func items(_ qids: [String]) async -> [WikidataLogoEntry] {
        let unique = Array(Set(qids.filter(Self.isValidQID))).sorted()
        guard !unique.isEmpty else { return [] }
        loadIfNeeded()
        let current = now()
        var cached: [String: WikidataLogoEntry] = [:]
        for group in document.groups.values where current.timeIntervalSince(group.refreshedAt) < Self.refreshInterval {
            for entry in group.entries where cached[entry.qid] == nil { cached[entry.qid] = entry }
        }
        for (qid, entry) in document.itemsCache ?? [:] where cached[qid] == nil { cached[qid] = entry }
        let missingDates = document.missingItems ?? [:]
        let toFetch = unique.filter { qid in
            if cached[qid] != nil { return false }
            if let checked = missingDates[qid], current.timeIntervalSince(checked) < Self.refreshInterval { return false }
            return true
        }
        if !toFetch.isEmpty {
            let chunkSize = 80
            var idx = 0
            while idx < toFetch.count, !Task.isCancelled {
                let batch = Array(toFetch[idx..<min(idx + chunkSize, toFetch.count)])
                idx += chunkSize
                let batchKey = "items:\(batch.joined(separator: ","))"
                if let running = refreshes[batchKey] {
                    await running.value
                } else {
                    let task = Task { await self.refreshItems(qids: batch) }
                    refreshes[batchKey] = task
                    await task.value
                    refreshes[batchKey] = nil
                }
            }
            for (qid, entry) in document.itemsCache ?? [:] { cached[qid] = entry }
        }
        return unique.compactMap { cached[$0] }
    }

    private func refreshItems(qids: [String]) async {
        guard var components = URLComponents(string: Self.endpoint) else { return }
        components.queryItems = [URLQueryItem(name: "query", value: Self.itemQuery(qids: qids)), URLQueryItem(name: "format", value: "json")]
        guard let url = components.url,
              let data = await request(URLRequest(url: url), accept: "application/sparql-results+json"),
              let entries = Self.parseEntries(data) else { return }
        var cache = document.itemsCache ?? [:]
        var missing = document.missingItems ?? [:]
        let returned = Set(entries.map(\.qid))
        let stamp = now()
        for entry in entries {
            cache[entry.qid] = entry
            missing[entry.qid] = nil
        }
        for qid in qids where !returned.contains(qid) {
            missing[qid] = stamp
        }
        document.itemsCache = cache
        document.missingItems = missing
        _ = write()
    }

    static let teamTypes = ["Q12973014", "Q847017"]

    public func teams(league qid: String) async -> [WikidataLogoEntry] {
        guard Self.isValidQID(qid) else { return [] }
        return await entries(group: "teams:\(qid)", query: Self.teamQuery(league: qid))
    }

    public func refreshedAt(country: String) -> Date? {
        loadIfNeeded()
        return Self.countryItems[country].flatMap { document.groups["country:\($0)"]?.refreshedAt }
    }

    public func licence(forFile file: String) async -> String? {
        loadIfNeeded()
        if let stored = document.licences[file] { return stored.isEmpty ? nil : stored }
        guard let url = Self.licenceURL(file: file),
              let data = await request(URLRequest(url: url), accept: "application/json") else { return nil }
        let text = Self.parseLicence(data) ?? ""
        document.licences[file] = text
        if let artist = Self.parseArtist(data) { document.artists = (document.artists ?? [:]).merging([file: artist]) { _, new in new } }
        _ = write()
        return text.isEmpty ? nil : text
    }

    public func prefetchLicences(forFiles files: [String]) async {
        loadIfNeeded()
        let missing = Array(Set(files)).sorted().filter { document.licences[$0] == nil }
        guard !missing.isEmpty else { return }
        let chunkSize = 40
        var changed = false
        var start = 0
        while start < missing.count, !Task.isCancelled {
            let chunk = Array(missing[start..<min(start + chunkSize, missing.count)])
            start += chunkSize
            guard let url = Self.licenceBatchURL(files: chunk),
                  let data = await request(URLRequest(url: url), accept: "application/json") else { continue }
            let parsed = Self.parseLicenceBatch(data, requested: chunk)
            for file in chunk {
                guard let info = parsed[file] else { continue }
                document.licences[file] = info.licence ?? ""
                if let artist = info.artist, !artist.isEmpty {
                    document.artists = (document.artists ?? [:]).merging([file: artist]) { _, new in new }
                }
                changed = true
            }
        }
        if changed { _ = write() }
    }

    public func credit(forFile file: String) async -> String? {
        guard let licence = await licence(forFile: file), Self.requiresCredit(licence: licence),
              let page = Self.filePageURL(file: file) else { return nil }
        let artist = document.artists?[file].flatMap { $0.isEmpty ? nil : $0 } ?? "unknown author"
        return "Logo: \(file) by \(artist), \(licence), \(page.absoluteString)"
    }

    public func allowedLicence(forFile file: String) async -> String? {
        guard let text = await licence(forFile: file), Self.isAllowed(licence: text) else { return nil }
        return text
    }

    public static func isAllowed(licence: String) -> Bool {
        let text = licence.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasPrefix("public domain") || text.hasPrefix("pd-") || text == "pd" || text.hasPrefix("cc0") || text.hasPrefix("cc-zero") { return true }
        let tokens = text.replacingOccurrences(of: "-", with: " ").split(separator: " ").map(String.init)
        guard tokens.first == "cc", tokens.count >= 2 else { return false }
        let rest = Array(tokens.dropFirst())
        guard rest.first == "by" else { return false }
        let terms = rest.dropFirst().prefix { Double($0) == nil }
        return terms.isEmpty || terms.elementsEqual(["sa"])
    }

    public static func requiresCredit(licence: String) -> Bool {
        isAllowed(licence: licence) && licence.lowercased().replacingOccurrences(of: "-", with: " ").hasPrefix("cc by")
    }

    static func filePageURL(file: String) -> URL? {
        guard !file.contains("/"), !file.contains("?"), !file.contains("#"),
              let encoded = file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "https://commons.wikimedia.org/wiki/File:\(encoded)")
    }

    static func parseArtist(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pages = (root["query"] as? [String: Any])?["pages"] as? [String: Any] else { return nil }
        for case let page as [String: Any] in pages.values {
            let info = (page["imageinfo"] as? [[String: Any]])?.first
            if let html = ((info?["extmetadata"] as? [String: Any])?["Artist"] as? [String: Any])?["value"] as? String {
                let plain = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !plain.isEmpty { return plain }
            }
        }
        return nil
    }

    private func entries(group key: String, query: String) async -> [WikidataLogoEntry] {
        loadIfNeeded()
        let stored = document.groups[key]
        if let stored, now().timeIntervalSince(stored.refreshedAt) < Self.refreshInterval { return stored.entries }
        if let running = refreshes[key] {
            await running.value
        } else {
            let task = Task { await self.refresh(group: key, query: query) }
            refreshes[key] = task
            await task.value
            refreshes[key] = nil
        }
        return document.groups[key]?.entries ?? stored?.entries ?? []
    }

    private func refresh(group key: String, query: String) async {
        guard var components = URLComponents(string: Self.endpoint) else { return }
        components.queryItems = [URLQueryItem(name: "query", value: query), URLQueryItem(name: "format", value: "json")]
        guard let url = components.url,
              let data = await request(URLRequest(url: url), accept: "application/sparql-results+json"),
              let entries = Self.parseEntries(data) else { return }
        if let old = document.groups[key] {
            for entry in old.entries {
                document.licences[entry.file] = nil
                document.artists?[entry.file] = nil
            }
        }
        document.groups[key] = Group(refreshedAt: now(), entries: entries)
        _ = write()
    }

    private func request(_ original: URLRequest, accept: String) async -> Data? {
        var request = original
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.timeoutInterval = 60
        for attempt in 0..<2 {
            guard !Task.isCancelled else { return nil }
            if attempt == 0 {
                let current = now()
                let slot = max(current, nextRequestAt ?? current)
                let wait = slot.timeIntervalSince(current)
                if wait > 0 {
                    await sleep(wait)
                    guard !Task.isCancelled else { return nil }
                }
                let afterSleep = max(now(), slot)
                nextRequestAt = max(nextRequestAt ?? afterSleep, afterSleep.addingTimeInterval(Self.requestSpacing))
            }
            guard let (data, status) = try? await fetch(request) else { return nil }
            if status == 429 || status == 502 || status == 503 {
                if attempt == 0 {
                    let current = now()
                    let retrySlot = max(current.addingTimeInterval(Self.retryDelay), nextRequestAt ?? current)
                    let wait = retrySlot.timeIntervalSince(current)
                    if wait > 0 {
                        await sleep(wait)
                        guard !Task.isCancelled else { return nil }
                    }
                    let afterSleep = max(now(), retrySlot)
                    nextRequestAt = max(nextRequestAt ?? afterSleep, afterSleep.addingTimeInterval(Self.requestSpacing))
                    continue
                }
                return nil
            }
            guard (200...299).contains(status), data.count <= Self.maximumResponseBytes else { return nil }
            return data
        }
        return nil
    }

    static func channelQuery(countryItem: String) -> String {
        let types = channelTypes.map { "wd:\($0)" }.joined(separator: " ")
        let isNorthAmerica = countryItem == "Q16" || countryItem == "Q30"
        let altLangs = isNorthAmerica ? "\"fr\", \"en\", \"mul\"" : "\"en\", \"fr\", \"mul\", \"de\", \"es\", \"it\", \"nl\", \"pt\", \"pl\", \"sv\", \"tr\""
        let labelLangs = isNorthAmerica ? "en,fr,mul" : "en,fr,mul,de,es,it,nl,pt,pl,sv,tr"
        return """
        SELECT ?item ?itemLabel (SAMPLE(?logo) AS ?logoFile) (GROUP_CONCAT(DISTINCT ?alt; separator="|") AS ?alts) WHERE {
          VALUES ?type { \(types) }
          ?item wdt:P31 ?type ; wdt:P17 wd:\(countryItem) ; wdt:P154 ?logo .
          OPTIONAL { ?item rdfs:label|skos:altLabel ?alt . FILTER(LANG(?alt) IN (\(altLangs))) }
          SERVICE wikibase:label { bd:serviceParam wikibase:language "\(labelLangs)". }
        } GROUP BY ?item ?itemLabel
        """
    }

    public static func teamQuery(league qid: String) -> String {
        let types = teamTypes.map { "wd:\($0)" }.joined(separator: " ")
        return """
        SELECT ?item ?itemLabel (SAMPLE(?logo) AS ?logoFile) (GROUP_CONCAT(DISTINCT ?alt; separator="|") AS ?alts) WHERE {
          VALUES ?type { \(types) }
          ?item wdt:P31/wdt:P279* ?type ; wdt:P118 wd:\(qid) ; wdt:P154 ?logo .
          FILTER NOT EXISTS { ?item wdt:P576 ?dissolved }
          OPTIONAL { ?item skos:altLabel ?alt . FILTER(LANG(?alt) = "en") }
          SERVICE wikibase:label { bd:serviceParam wikibase:language "en". }
        } GROUP BY ?item ?itemLabel
        """
    }

    static func itemQuery(qids: [String]) -> String {
        let values = qids.map { "wd:\($0)" }.joined(separator: " ")
        return """
        SELECT ?item ?itemLabel (SAMPLE(?logo) AS ?logoFile) (GROUP_CONCAT(DISTINCT ?alt; separator="|") AS ?alts) WHERE {
          VALUES ?item { \(values) }
          ?item wdt:P154 ?logo .
          OPTIONAL { ?item skos:altLabel ?alt . FILTER(LANG(?alt) IN ("en", "fr", "mul")) }
          SERVICE wikibase:label { bd:serviceParam wikibase:language "en,fr,mul". }
        } GROUP BY ?item ?itemLabel
        """
    }

    static func parseEntries(_ data: Data) -> [WikidataLogoEntry]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [String: Any],
              let bindings = results["bindings"] as? [[String: Any]] else { return nil }
        func value(_ binding: [String: Any], _ name: String) -> String? {
            (binding[name] as? [String: Any])?["value"] as? String
        }
        var seen = Set<String>()
        var entries: [WikidataLogoEntry] = []
        for binding in bindings {
            guard let itemURL = value(binding, "item"), let qid = itemURL.split(separator: "/").last.map(String.init),
                  qid.hasPrefix("Q"), seen.insert(qid).inserted,
                  let label = value(binding, "itemLabel"), label != qid, !label.isEmpty,
                  let logo = value(binding, "logoFile"), let file = commonsFile(fromURL: logo) else { continue }
            let alts = (value(binding, "alts") ?? "").split(separator: "|").map(String.init).filter { !$0.isEmpty }
            entries.append(WikidataLogoEntry(qid: qid, label: label, altLabels: alts.sorted(), file: file))
        }
        return entries.sorted { $0.qid < $1.qid }
    }

    static func commonsFile(fromURL text: String) -> String? {
        guard let url = URL(string: text), url.host?.hasSuffix("wikimedia.org") == true,
              url.path.contains("Special:FilePath/") else { return nil }
        let name = url.lastPathComponent
        return name.isEmpty || name.contains("/") ? nil : name
    }

    public static func imageURL(file: String, width: Int = renditionWidth) -> URL? {
        let width = min(max(width, 1), 1_024)
        guard !file.isEmpty, !file.contains("/"), !file.contains("?"), !file.contains("#"),
              let encoded = file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "https://commons.wikimedia.org/wiki/Special:FilePath/\(encoded)?width=\(width)")
    }

    static func licenceURL(file: String) -> URL? {
        guard var components = URLComponents(string: "https://commons.wikimedia.org/w/api.php") else { return nil }
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "titles", value: "File:\(file)"),
            URLQueryItem(name: "prop", value: "imageinfo"), URLQueryItem(name: "iiprop", value: "extmetadata"),
            URLQueryItem(name: "format", value: "json")
        ]
        if let encoded = components.percentEncodedQuery {
            components.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        return components.url
    }

    static func licenceBatchURL(files: [String]) -> URL? {
        guard !files.isEmpty, var components = URLComponents(string: "https://commons.wikimedia.org/w/api.php") else { return nil }
        let titles = files.map { "File:\($0)" }.joined(separator: "|")
        components.queryItems = [
            URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "titles", value: titles),
            URLQueryItem(name: "prop", value: "imageinfo"), URLQueryItem(name: "iiprop", value: "extmetadata"),
            URLQueryItem(name: "format", value: "json")
        ]
        if let encoded = components.percentEncodedQuery {
            components.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        return components.url
    }

    static func parseLicenceBatch(_ data: Data, requested: [String]) -> [String: (licence: String?, artist: String?)] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = root["query"] as? [String: Any],
              let pages = query["pages"] as? [String: Any] else { return [:] }
        var normalizedToRequested: [String: [String]] = [:]
        for file in requested {
            let title = "File:\(file)"
            normalizedToRequested[title, default: []].append(file)
            normalizedToRequested[title.replacingOccurrences(of: "_", with: " "), default: []].append(file)
        }
        if let normalized = query["normalized"] as? [[String: Any]] {
            for item in normalized {
                guard let from = item["from"] as? String, let to = item["to"] as? String,
                      let files = normalizedToRequested[from] else { continue }
                normalizedToRequested[to, default: []].append(contentsOf: files)
            }
        }
        var results: [String: (licence: String?, artist: String?)] = [:]
        for case let page as [String: Any] in pages.values {
            guard let title = page["title"] as? String else { continue }
            let info = (page["imageinfo"] as? [[String: Any]])?.first
            let metadata = info?["extmetadata"] as? [String: Any]
            var licence: String?
            for name in ["LicenseShortName", "UsageTerms"] {
                if let text = (metadata?[name] as? [String: Any])?["value"] as? String, !text.isEmpty {
                    licence = text
                    break
                }
            }
            var artist: String?
            if let html = (metadata?["Artist"] as? [String: Any])?["value"] as? String {
                let plain = html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !plain.isEmpty { artist = plain }
            }
            let targets = normalizedToRequested[title] ?? {
                let stripped = title.hasPrefix("File:") ? String(title.dropFirst("File:".count)) : title
                return requested.filter { $0 == stripped || $0.replacingOccurrences(of: "_", with: " ") == stripped }
            }()
            for file in targets { results[file] = (licence, artist) }
        }
        return results
    }

    static func parseLicence(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pages = (root["query"] as? [String: Any])?["pages"] as? [String: Any] else { return nil }
        for case let page as [String: Any] in pages.values {
            let info = (page["imageinfo"] as? [[String: Any]])?.first
            let metadata = info?["extmetadata"] as? [String: Any]
            for name in ["LicenseShortName", "UsageTerms"] {
                if let text = (metadata?[name] as? [String: Any])?["value"] as? String, !text.isEmpty { return text }
            }
        }
        return nil
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode(Document.self, from: data) else { return }
        if stored.version == Self.version {
            document = stored
        } else if stored.version == 2 {
            document = Document(version: Self.version, groups: [:], licences: stored.licences, artists: stored.artists)
        }
        for (file, licence) in document.licences where licence.isEmpty && file.contains("+") {
            document.licences[file] = nil
        }
    }

    private func write() -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try JSONEncoder().encode(document).write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 70
        config.timeoutIntervalForResource = 90
        config.waitsForConnectivity = false
        return OfflineNetworkSession.make(configuration: config)
    }()

    public static let fetchRequest: Fetch = { request in
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw MetadataDiscoveryHTTPError.invalidResponse }
        return (data, http.statusCode)
    }
}
