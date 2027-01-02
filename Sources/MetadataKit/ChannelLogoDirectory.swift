import CoreModels
import CoreNetworking
import CoreSecureStore
import Foundation

public actor ChannelLogoDirectory {
    public static let shared = ChannelLogoDirectory()

    private let settings: any MetadataProviderSettingsStoring
    private let networks: TMDbNetworkDirectory
    private let stations = WikidataStations()
    private let cache: MetadataDiskCache
    private let baseline = MetadataEnrichmentConfig.resolved()
    private let access: @Sendable () -> TMDbAccess
    private var client: TMDbNetworkLogoClient?
    private var credentialRevision: UInt64?
    private var scope: String?

    init(
        settings: any MetadataProviderSettingsStoring = MetadataProviderSettingsStore(),
        networks: TMDbNetworkDirectory = TMDbNetworkDirectory(fileURL: TMDbNetworkDirectory.defaultFileURL()),
        cache: MetadataDiskCache = .shared,
        access: @escaping @Sendable () -> TMDbAccess = {
            let keys = TMDBUserKeyStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
            return MetadataProviderConfig.resolved().withUserToken(keys.load()).tmdb
        }
    ) {
        self.settings = settings
        self.networks = networks
        self.cache = cache
        self.access = access
    }

    static func key(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public func logo(name: String, country: String?) async -> URL? {
        let name = IPTVChannelName.cleaned(name)
        guard !Task.isCancelled, !name.isEmpty, name.utf8.count <= 256 else { return nil }
        let region = country?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let preferences = settings.load()
        let config = baseline.merged(withUserOverrides: preferences)
        let revision = TMDBUserKeyStore.mutationRevision
        for source in config.order where (source == .tmdb || source == .wikidata) && config.isEnabled(source) {
            guard !Task.isCancelled, settings.load() == preferences else { return nil }
            let result: URL?
            switch source {
            case .tmdb:
                result = await networkLogo(name: name, region: region, revision: revision)
            case .wikidata:
                guard let region, let file = await stations.file(name: name, country: region),
                      settings.load() == preferences else { continue }
                result = await CommonsArtwork.shared.approved(WikidataArtworkProvider.commonsFileURL(file, width: 704))
            default: continue
            }
            guard !Task.isCancelled, settings.load() == preferences, revision == TMDBUserKeyStore.mutationRevision else { return nil }
            if let result { return result }
        }
        return nil
    }

    private func networkLogo(name: String, region: String?, revision: UInt64) async -> URL? {
        if credentialRevision != revision {
            let access = access()
            client = access.isEnabled ? TMDbNetworkLogoClient(access: access) : nil
            credentialRevision = revision
            scope = access.credentialID
        }
        guard let client, let entry = await networks.uniqueNetwork(named: name),
              revision == credentialRevision, revision == TMDBUserKeyStore.mutationRevision, !Task.isCancelled,
              baseline.merged(withUserOverrides: settings.load()).isEnabled(.tmdb) else { return nil }
        let key = "network:\(entry.id):\(region ?? ""):\(scope ?? "")"
        if let cached = await cache.cached(key) { return cached }
        do {
            guard let logo = try await client.logo(forNetworkID: entry.id),
                  !Task.isCancelled, revision == TMDBUserKeyStore.mutationRevision,
                  Self.key(logo.name) == Self.key(name), region == nil || region == logo.originCountry else { return nil }
            await cache.storeForLookup(logo.logoURL, for: key)
            return logo.logoURL
        } catch {
            if !Task.isCancelled { PlozzLog.networking.error("TMDB network artwork unavailable.") }
            return nil
        }
    }
}

actor WikidataStations {
    private static let countries = [
        "CA": "Q16", "US": "Q30", "GB": "Q145", "FR": "Q142", "DE": "Q183", "AT": "Q40", "ES": "Q29",
        "IT": "Q38", "NL": "Q55", "MX": "Q96", "BR": "Q155", "AU": "Q408", "BE": "Q31", "CH": "Q39",
        "SE": "Q34", "NO": "Q20", "DK": "Q35", "FI": "Q33", "PT": "Q45", "TR": "Q43", "IE": "Q27",
        "NZ": "Q664", "IN": "Q668", "GR": "Q41", "PL": "Q36", "CZ": "Q213", "AL": "Q222", "UA": "Q212"
    ]
    private struct Catalog: Codable {
        let expires: Date
        let files: [String: String]
    }
    private let limiter = RateLimiter(requestsPerSecond: 0.2, burst: 1)
    private var catalogs: [String: Catalog] = [:]
    private var pending: [String: Task<Catalog, Never>] = [:]

    func file(name: String, country: String) async -> String? {
        guard let qid = Self.countries[country], !Task.isCancelled else { return nil }
        let key = ChannelLogoDirectory.key(name)
        if let catalog = catalogs[qid], catalog.expires > Date() { return catalog.files[key] }
        if let request = pending[qid] { return await request.value.files[key] }
        let request = Task { await load(qid) }
        pending[qid] = request
        let catalog = await request.value
        pending[qid] = nil
        catalogs[qid] = catalog
        return catalog.files[key]
    }

    private func load(_ qid: String) async -> Catalog {
        let file = URL.cachesDirectory.appending(path: "Plozz/Stations/\(qid).json")
        if let data = try? Data(contentsOf: file), let catalog = try? JSONDecoder().decode(Catalog.self, from: data),
           catalog.expires > Date() { return catalog }
        let query = """
        SELECT DISTINCT ?label ?logo WHERE {
          VALUES ?type { wd:Q2001305 wd:Q141683 wd:Q1616075 wd:Q15265344 wd:Q1254874 wd:Q561068 wd:Q5009242 }
          ?item wdt:P31 ?type ; wdt:P17 wd:\(qid) ; wdt:P154 ?logo ; rdfs:label|skos:altLabel ?label .
          FILTER(LANG(?label) IN ("en","fr","mul","de","es","it","nl","pt","pl","sv","tr"))
        }
        """
        var endpoint = URLComponents(string: "https://query.wikidata.org/sparql")!
        endpoint.queryItems = [.init(name: "query", value: query), .init(name: "format", value: "json")]
        await limiter.acquire()
        do {
            var request = URLRequest(url: endpoint.url!)
            request.setValue("application/sparql-results+json", forHTTPHeaderField: "Accept")
            let response = try await MetadataDiscoveryHTTPClient().decode(Response.self, from: request)
            let catalog = Catalog(expires: Date().addingTimeInterval(30 * 86_400), files: response.files)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(catalog).write(to: file, options: .atomic)
            return catalog
        } catch {
            PlozzLog.networking.error("Could not refresh Wikidata stations.")
            return Catalog(expires: Date().addingTimeInterval(300), files: [:])
        }
    }

    struct Response: Decodable {
        struct Results: Decodable { let bindings: [Row] }
        struct Row: Decodable {
            struct Field: Decodable { let value: String }
            let label: Field
            let logo: Field
        }
        let results: Results

        var files: [String: String] {
            var candidates: [String: Set<String>] = [:]
            for row in results.bindings {
                guard var url = URLComponents(string: row.logo.value), url.host == "commons.wikimedia.org" else { continue }
                url.scheme = "https"
                guard let address = url.url, let file = CommonsArtwork.fileName(for: address) else { continue }
                candidates[ChannelLogoDirectory.key(row.label.value), default: []].insert(file)
            }
            return candidates.compactMapValues { $0.count == 1 ? $0.first : nil }
        }
    }
}
