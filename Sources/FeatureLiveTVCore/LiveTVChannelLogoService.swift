import CoreModels
import Foundation
import os
import MetadataKit
#if canImport(OSLog)
import OSLog
#endif

public struct LiveTVLogoRequest: Equatable, Sendable {
    public let identity: LiveTVChannelLogoIdentity
    public let query: LiveTVTMDbChannelQuery
    public var key: LiveTVChannelLogoKey { identity.key }
    public let matchesAutomatically: Bool
    private var artworkEvidence: LiveTVArtworkIdentity.Evidence?
    var artworkIdentity: LiveTVArtworkIdentity? {
        artworkEvidence.flatMap { LiveTVArtworkIdentity(query: query, evidence: $0) }
    }

    public init(identity: LiveTVChannelLogoIdentity, query: LiveTVTMDbChannelQuery, matchesAutomatically: Bool) {
        self.identity = identity
        self.query = query
        self.matchesAutomatically = matchesAutomatically
    }

    public init(channel: LiveTVChannel) {
        let query = LiveTVTMDbChannelQuery(channel: channel)
        self.init(
            identity: LiveTVChannelLogoIdentity(channel: channel), query: Self.broadcasterQuery(for: query) ?? query,
            matchesAutomatically: channel.source == .iptv
        )
        if query == self.query, !identity.nameKey.hasPrefix("event:") {
            artworkEvidence = LiveTVArtworkIdentity.Evidence(channel)
        }
    }

    static func broadcasterQuery(for query: LiveTVTMDbChannelQuery) -> LiveTVTMDbChannelQuery? {
        guard LiveTVChannelKind.isEvent(name: query.name, groups: query.groups),
              LiveTVEventLogo.numberedTag(name: query.name, groups: query.groups) == nil,
              LiveTVSportsEventParser.parse(query.name, groups: query.groups) == nil,
              let broadcaster = LiveTVSportsBroadcaster.broadcaster(name: query.name, groups: query.groups) else { return nil }
        return LiveTVTMDbChannelQuery(
            name: broadcaster.displayName, groups: [], country: LiveTVTMDbLogoMatcher.country(for: query)
        )
    }
}

struct LiveTVLogoSeamCounts: Equatable, Sendable {
    var override = 0
    var tmdb = 0
    var wikidata = 0
    var xmltv = 0
    var text = 0
    var tmdbAccess = false

    var line: String {
        "LIVE_TV event=logoSeam tmdbAccess=\(tmdbAccess) override=\(override) tmdb=\(tmdb) wikidata=\(wikidata) xmltv=\(xmltv) text=\(text)"
    }
}

enum LiveTVLogoSeamLog {
    nonisolated(unsafe) static var sink: (@Sendable (String) -> Void) = { line in
        #if canImport(OSLog)
        Logger(subsystem: "com.plozz.app", category: "livetv").notice("PLZXHAND \(line, privacy: .public)")
        #endif
    }
    static func emit(_ line: String) { sink(line) }
}

public struct LiveTVLogoNetworkResult: Identifiable, Equatable, Sendable {
    public let entry: TMDbNetworkEntry
    public var id: Int { entry.id }
}

public actor LiveTVChannelLogoService {
    public typealias AccessProvider = @Sendable () -> TMDbAccess

    public static let batchSize = 100

    public nonisolated let store: LiveTVChannelLogoStore
    public nonisolated let directory: TMDbNetworkDirectory
    public nonisolated let wikidata: WikidataLogoDirectory
    private nonisolated let accessProvider: AccessProvider
    private let http: MetadataDiscoveryHTTPClient
    private let limiter = RateLimiter(requestsPerSecond: 10, burst: 5)
    private let breaker = ProviderCircuitBreaker()
    private var matcher: (refreshedAt: Date, value: LiveTVTMDbLogoMatcher)?
    private var wikidataMatchers: [String: (refreshedAt: Date, value: LiveTVWikidataLogoMatcher)] = [:]
    private var inFlightNetworks: [Int: Task<TMDbNetworkLogo?, Error>] = [:]
    private var lastAccess: TMDbAccess?
    private let measureGuideIcon: @Sendable (URL) async -> LiveTVLogoSize?
    private var guideIconSizes: [URL: LiveTVLogoSize?] = [:]
    private nonisolated let guideIconState: GuideIconState

    private final class GuideIconState: @unchecked Sendable {
        private let lock = NSLock()
        private var crisp = Set<URL>()
        private var rejected = Set<URL>()
        private let store: LiveTVChannelLogoStore
        init(store: LiveTVChannelLogoStore) { self.store = store }
        func record(_ sizes: [URL: LiveTVLogoSize]) {
            lock.withLock { for (url, size) in sizes where Self.isSharp(size) { crisp.insert(url) } }
        }
        func reject(_ urls: Set<URL>) { lock.withLock { rejected = urls } }
        func isDrawable(_ url: URL) -> Bool {
            let (known, isRejected) = lock.withLock { (crisp.contains(url), rejected.contains(url)) }
            if isRejected { return false }
            if known { return true }
            guard case let size?? = store.iconSize(for: url) else { return false }
            return Self.isSharp(size)
        }
        static func isSharp(_ size: LiveTVLogoSize) -> Bool { LiveTVLogoQuality.isCrisp(size, for: .guide) }
        var count: Int { lock.withLock { crisp.count } }
    }

    private let measureLogoColour: @Sendable (URL) async -> Bool?
    private nonisolated let colourState: ColourState

    private final class ColourState: @unchecked Sendable {
        private let store: LiveTVChannelLogoStore
        init(store: LiveTVChannelLogoStore) { self.store = store }
        func isMonochrome(_ url: URL) -> Bool? { store.isMonochrome(url) ?? nil }
        func record(_ url: URL, _ value: Bool?) {
            guard let value else { lock.withLock { _ = failed.insert(url) }; return }
            store.recordMonochrome(value, for: url)
        }
        func wasAttempted(_ url: URL) -> Bool { store.isMonochrome(url) != nil || lock.withLock { failed.contains(url) } }
        private let lock = NSLock()
        private var failed = Set<URL>()
    }

    static let maximumColourMeasurements = 150

    public init(
        store: LiveTVChannelLogoStore, directory: TMDbNetworkDirectory, wikidata: WikidataLogoDirectory,
        accessProvider: @escaping AccessProvider,
        http: MetadataDiscoveryHTTPClient = MetadataDiscoveryHTTPClient(),
        measureGuideIcon: @escaping @Sendable (URL) async -> LiveTVLogoSize? = { await LiveTVGuideIconMeasurer.measure($0) },
        measureLogoColour: @escaping @Sendable (URL) async -> Bool? = { await LiveTVLogoColourMeasurer.isMonochrome(at: $0) }
    ) {
        self.measureLogoColour = measureLogoColour
        self.colourState = ColourState(store: store)
        self.measureGuideIcon = measureGuideIcon
        self.guideIconState = GuideIconState(store: store)
        self.store = store
        self.directory = directory
        self.wikidata = wikidata
        self.accessProvider = accessProvider
        self.http = http
    }

    public static let shared = LiveTVChannelLogoService(
        store: LiveTVChannelLogoStore(fileURL: LiveTVChannelLogoStore.defaultFileURL()),
        directory: TMDbNetworkDirectory(fileURL: TMDbNetworkDirectory.defaultFileURL()),
        wikidata: WikidataLogoDirectory(fileURL: WikidataLogoDirectory.defaultFileURL()),
        accessProvider: { SharedAccess.current }
    )

    public static func configureShared(accessProvider: @escaping AccessProvider) {
        SharedAccess.set(accessProvider)
    }

    private final class SharedAccess: @unchecked Sendable {
        private static let box = SharedAccess()
        private let lock = NSLock()
        private var provider: AccessProvider = { .disabled }
        static var current: TMDbAccess { box.lock.withLock { box.provider }() }
        static func set(_ value: @escaping AccessProvider) { box.lock.withLock { box.provider = value } }
    }

    public nonisolated var isTMDbEnabled: Bool { accessProvider().isEnabled }

    public nonisolated func storedLogoURL(for identity: LiveTVChannelLogoIdentity) -> URL? {
        storedLogoURL(for: identity, tmdbEnabled: isTMDbEnabled)
    }

    public nonisolated func storedLogoURLs(for identities: [LiveTVChannelLogoIdentity]) -> [LiveTVChannelLogoKey: URL] {
        let enabled = isTMDbEnabled
        var urls: [LiveTVChannelLogoKey: URL] = [:]
        for identity in identities {
            if let url = storedLogoURL(for: identity, tmdbEnabled: enabled) { urls[identity.key] = url }
        }
        return urls
    }

    private nonisolated func storedLogoURL(for identity: LiveTVChannelLogoIdentity, tmdbEnabled: Bool) -> URL? {
        storedLogoURL(for: identity.key, nameKey: identity.nameKey, tmdbEnabled: tmdbEnabled)
    }

    private nonisolated func storedLogoURL(
        for key: LiveTVChannelLogoKey, nameKey: String?, tmdbEnabled: Bool
    ) -> URL? {
        storedLogoCandidate(for: key, nameKey: nameKey, tmdbEnabled: tmdbEnabled)?.url
    }

    private nonisolated func storedLogoCandidate(
        for key: LiveTVChannelLogoKey, nameKey: @autoclosure () -> String?,
        legacyNameKey: @autoclosure () -> String? = nil, tmdbEnabled: Bool
    ) -> LiveTVLogoCandidate? {
        if let override = store.override(for: key) {
            switch override {
            case .url(let url): return LiveTVLogoCandidate(source: .override, url: url, size: nil)
            case .tmdbNetwork(let id):
                if let network = store.network(id: id), let url = network.logoURL {
                    registerNetworkLogo(url, network)
                    return LiveTVLogoCandidate(source: .override, url: url, size: nil)
                }
            }
        }
        guard let nameKey = nameKey() else { return nil }
        let legacy = store.needsNameKeyMigration ? legacyNameKey() : nil
        let match = tmdbEnabled ? store.match(for: key, nameKey: nameKey, legacyNameKey: legacy) : nil
        var candidates: [LiveTVLogoCandidate] = []
        if let match, let candidate = tmdbCandidate(for: match) { candidates.append(candidate) }
        if case .logo(_, let file)? = store.wikidataMatch(for: key, nameKey: nameKey, legacyNameKey: legacy),
           let url = WikidataLogoDirectory.imageURL(file: file) {
            candidates.append(LiveTVLogoCandidate(source: .wikidata, url: url, size: Self.isVectorFile(file) ? .vector : nil))
        }
        guard candidates.count > 1 else { return candidates.first }
        var isNetwork = false
        if case .network? = match { isNetwork = true }
        return LiveTVLogoQuality.choose(candidates, tmdbIsNetworkMatch: isNetwork, isMonochrome: { colourState.isMonochrome($0) })
    }

    private nonisolated func tmdbCandidate(for key: LiveTVChannelLogoKey, nameKey: String?) -> LiveTVLogoCandidate? {
        guard let match = store.match(for: key, nameKey: nameKey) else { return nil }
        return tmdbCandidate(for: match)
    }

    private nonisolated func tmdbCandidate(for match: LiveTVChannelLogoMatch) -> LiveTVLogoCandidate? {
        switch match {
        case .network(let id, let path):
            guard let url = TMDbNetworkLogoClient.imageURL(filePath: path) else { return nil }
            let network = store.network(id: id)
            registerNetworkLogo(url, network)
            return LiveTVLogoCandidate(source: .tmdb, url: url, size: Self.rasterSize(network))
        case .show(_, let path):
            return TMDbNetworkLogoClient.imageURL(filePath: path).map { LiveTVLogoCandidate(source: .tmdb, url: $0, size: nil) }
        case .none: return nil
        }
    }

    private nonisolated func registerNetworkLogo(_ url: URL, _ network: TMDbNetworkLogo?) {
        let variants = network?.variantURLs ?? []
        let known = LiveTVNetworkLogoRegistry.shared.variants(for: url)
        if known == nil || known?.count != max(variants.count, 1) {
            LiveTVNetworkLogoRegistry.shared.register(defaultURL: url, variants: variants)
        }
    }

    private static func rasterSize(_ network: TMDbNetworkLogo?) -> LiveTVLogoSize? {
        guard let width = network?.pixelWidth, let height = network?.pixelHeight else { return nil }
        return .raster(width: width, height: height)
    }

    static func isVectorFile(_ file: String) -> Bool { file.lowercased().hasSuffix(".svg") }

    private nonisolated func tmdbLogoIsSoft(_ identity: LiveTVChannelLogoIdentity) -> Bool {
        guard case .network(let id, _)? = store.match(for: identity.key, nameKey: identity.nameKey),
              let size = Self.rasterSize(store.network(id: id)) else { return false }
        return !LiveTVLogoQuality.isCrisp(size, for: .hero)
    }

    private nonisolated func tmdbLogoIsMonochrome(_ identity: LiveTVChannelLogoIdentity) -> Bool {
        guard let url = tmdbCandidate(for: identity.key, nameKey: identity.nameKey)?.url else { return false }
        return colourState.isMonochrome(url) == true
    }

    public func preferColourLogos(
        _ requests: [LiveTVLogoRequest], publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async {
        let automatic = requests.filter { $0.matchesAutomatically && store.override(for: $0.key) == nil }
        guard !automatic.isEmpty, isTMDbEnabled else { return }
        let before = storedLogoURLs(for: automatic.map(\.identity))
        await measureColour(of: automatic.compactMap { tmdbCandidate(for: $0.key, nameKey: $0.identity.nameKey)?.url })
        let monochrome = automatic.filter { tmdbLogoIsMonochrome($0.identity) }
        guard !monochrome.isEmpty, !Task.isCancelled else { return }
        var lookup = LiveTVArtworkLookup<WikidataLogoEntry>()
        var answers = WikidataAnswers()
        await matchWikidata(monochrome, tmdbEnabled: true, lookup: &lookup, answers: &answers, publish: { _ in })
        await measureColour(of: monochrome.compactMap { request in
            guard case .logo(_, let file)? = store.wikidataMatch(for: request.identity) else { return nil }
            return WikidataLogoDirectory.imageURL(file: file)
        })
        guard !Task.isCancelled else { return }
        let changed = storedLogoURLs(for: automatic.map(\.identity)).filter { before[$0.key] != $0.value }
        if !changed.isEmpty { await publish(changed) }
    }

    private func measureColour(of urls: [URL]) async {
        var seen = Set<URL>()
        for url in urls where seen.insert(url).inserted && !colourState.wasAttempted(url) {
            if Task.isCancelled || colourMeasurements >= Self.maximumColourMeasurements { return }
            colourMeasurements += 1
            colourState.record(url, await measureLogoColour(url))
        }
    }

    private var colourMeasurements = 0

    public nonisolated func displayedLogoURL(for channel: LiveTVChannel) -> URL? {
        displayedLogo(for: channel)?.url
    }

    nonisolated func displayedLogo(for channel: LiveTVChannel) -> LiveTVLogoCandidate? {
        displayedLogo(for: channel, tmdbEnabled: isTMDbEnabled)
    }

    public nonisolated func displayedLogoURL(for channel: LiveTVChannel, tmdbEnabled: Bool) -> URL? {
        displayedLogo(for: channel, tmdbEnabled: tmdbEnabled)?.url
    }

    nonisolated func displayedLogo(for channel: LiveTVChannel, tmdbEnabled: Bool) -> LiveTVLogoCandidate? {
        let key = LiveTVChannelLogoKey(channel: channel)
        let hasAutomatic = store.hasAutomaticLogo(for: key, tmdbEnabled: tmdbEnabled)
        if let stored = storedLogoCandidate(
            for: key,
            nameKey: hasAutomatic ? LiveTVChannelLogoIdentity.nameKey(for: channel) : nil,
            legacyNameKey: hasAutomatic ? LiveTVChannelLogoIdentity.legacyNameKey(for: channel) : nil,
            tmdbEnabled: tmdbEnabled
        ) {
            return stored
        }
        if channel.source == .plozz { return channel.logoURL.map { LiveTVLogoCandidate(source: .curated, url: $0, size: nil) } }
        if let icon = channel.guideLogoURL, guideIconState.isDrawable(icon) {
            return LiveTVLogoCandidate(source: .xmltv, url: icon, size: nil)
        }
        #if os(tvOS)
        if channel.source == .iptv { return nil }
        #endif
        return channel.logoURL.map { LiveTVLogoCandidate(source: .curated, url: $0, size: nil) }
    }

    nonisolated func logoSeamCounts(for channels: [LiveTVChannel]) -> LiveTVLogoSeamCounts {
        var counts = LiveTVLogoSeamCounts()
        let enabled = isTMDbEnabled
        counts.tmdbAccess = enabled
        for channel in channels where channel.source != .plozz && !channel.isSectionMarker {
            let candidate = displayedLogo(for: channel, tmdbEnabled: enabled)
            switch candidate?.source {
            case .override?: counts.override += 1
            case .tmdb?: counts.tmdb += 1
            case .wikidata?: counts.wikidata += 1
            case .xmltv?: counts.xmltv += 1
            case .curated?, nil: counts.text += 1
            }
        }
        return counts
    }

    public nonisolated var drawableGuideIconCount: Int { guideIconState.count }

    public nonisolated func rejectGuideIcons(_ urls: Set<URL>) { guideIconState.reject(urls) }

    static let guideIconMeasureWidth = 6
    static let guideIconBatchSize = 24

    public func guideIconSizes(
        for urls: [URL], progress: @Sendable () async -> Void = {}
    ) async -> [URL: LiveTVLogoSize] {
        var sizes: [URL: LiveTVLogoSize] = [:]
        var unknown: [URL] = []
        for url in urls {
            var cached: LiveTVLogoSize?? = guideIconSizes[url]
            if cached == nil { cached = store.iconSize(for: url) }
            if let known = cached {
                guideIconSizes[url] = .some(known)
                if let size = known { sizes[url] = size }
            } else {
                unknown.append(url)
            }
        }
        guideIconState.record(sizes)
        if !sizes.isEmpty { await progress() }
        let measure = measureGuideIcon
        var start = 0
        while start < unknown.count, !Task.isCancelled {
            let batch = Array(unknown[start..<min(start + Self.guideIconBatchSize, unknown.count)])
            start += batch.count
            var measured: [URL: LiveTVLogoSize?] = [:]
            await withTaskGroup(of: (URL, LiveTVLogoSize?).self) { group in
                var next = 0
                func add() {
                    let url = batch[next]
                    next += 1
                    group.addTask { (url, await measure(url)) }
                }
                while next < min(Self.guideIconMeasureWidth, batch.count) { add() }
                while let (url, size) = await group.next() {
                    measured[url] = .some(size)
                    if next < batch.count, !Task.isCancelled { add() }
                }
            }
            if Task.isCancelled { break }
            var batchSizes: [URL: LiveTVLogoSize] = [:]
            for (url, size) in measured {
                guideIconSizes[url] = .some(size)
                if let size { batchSizes[url] = size; sizes[url] = size }
            }
            store.recordIconSizes(measured)
            guideIconState.record(batchSizes)
            if !batchSizes.isEmpty { await progress() }
        }
        return sizes
    }

    public nonisolated var regionalCountStats: (loaded: Int, saved: Int) { regionalStats.withLock { $0 } }
    private nonisolated let regionalStats = OSAllocatedUnfairLock(initialState: (loaded: 0, saved: 0))

    private struct RegionalCountsFile: Codable {
        var inputKey: UInt64
        var urls: [String]
        var counts: [Int]
    }

    public nonisolated func storedRegionalLogoCounts(inputKey: UInt64) -> [URL: Int]? {
        let url = store.sidecarURL(named: "regional-logo-counts.json")
        guard let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(RegionalCountsFile.self, from: data),
              file.inputKey == inputKey, file.urls.count == file.counts.count else { return nil }
        var counts: [URL: Int] = [:]
        for (text, count) in zip(file.urls, file.counts) { if let key = URL(string: text) { counts[key] = count } }
        regionalStats.withLock { $0.loaded += 1 }
        return counts
    }

    public nonisolated func saveRegionalLogoCounts(_ counts: [URL: Int], inputKey: UInt64) {
        let ordered = counts.sorted { $0.key.absoluteString < $1.key.absoluteString }
        let file = RegionalCountsFile(inputKey: inputKey, urls: ordered.map(\.key.absoluteString), counts: ordered.map(\.value))
        guard let data = try? JSONEncoder().encode(file) else { return }
        let url = store.sidecarURL(named: "regional-logo-counts.json")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: url, options: .atomic)) != nil { regionalStats.withLock { $0.saved += 1 } }
    }

    private nonisolated func legacyNameKey(for request: LiveTVLogoRequest) -> String? {
        guard store.needsNameKeyMigration, !request.identity.nameKey.hasPrefix("event:") else { return nil }
        return LiveTVTMDbLogoMatcher.normalized(LiveTVTMDbLogoMatcher.primaryKey(request.query.name))
    }

    public nonisolated func pendingRequests(_ requests: [LiveTVLogoRequest]) -> [LiveTVLogoRequest] {
        let tmdbEnabled = isTMDbEnabled
        let migrate = store.needsNameKeyMigration
        return requests.filter { request in
            guard request.matchesAutomatically, !store.hasOverride(request.key) else { return false }
            let legacy = migrate ? legacyNameKey(for: request) : nil
            let match = store.match(for: request.key, nameKey: request.identity.nameKey, legacyNameKey: legacy)
            if tmdbEnabled, match == nil { return true }
            if tmdbEnabled, let match, !Self.isNoMatch(match) { return false }
            let wikidataMatch = store.wikidataMatch(for: request.key, nameKey: request.identity.nameKey, legacyNameKey: legacy)
            if case .logo? = wikidataMatch { return false }
            if Self.eventLeague(of: request.identity) != nil { return true }
            if wikidataMatch == nil {
                return Self.hasWikidataList(request.query) || Self.hasCuratedWikidata(request.query)
            }
            return false
        }
    }

    private nonisolated static func eventLeague(of identity: LiveTVChannelLogoIdentity) -> LiveTVSportsLeague? {
        guard identity.nameKey.hasPrefix("event:") else { return nil }
        return LiveTVSportsLeague(rawValue: String(identity.nameKey.dropFirst("event:".count)))
    }

    private nonisolated static func hasWikidataList(_ query: LiveTVTMDbChannelQuery) -> Bool {
        LiveTVChannelKind.showLoopTitle(name: query.name, groups: query.groups) == nil
            && LiveTVTMDbLogoMatcher.country(for: query).map { WikidataLogoDirectory.countryItems[$0] != nil } == true
    }

    private nonisolated static func hasCuratedWikidata(_ query: LiveTVTMDbChannelQuery) -> Bool {
        guard LiveTVChannelKind.showLoopTitle(name: query.name, groups: query.groups) == nil else { return false }
        let country = LiveTVTMDbLogoMatcher.country(for: query)
        return LiveTVTMDbLogoMatcher.curatedWikidataQID(for: query, country: country) != nil
    }

    @discardableResult
    public nonisolated func noteCompleteLineup(channelIDsBySource: [String: Set<String>], iconURLs: Set<URL>) -> Int {
        store.noteCompleteLineup(channelIDsBySource: channelIDsBySource, iconURLs: iconURLs)
    }

    public func resolve(
        _ requests: [LiveTVLogoRequest],
        publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async {
        guard !requests.isEmpty, !Task.isCancelled else { return }
        let published: [LiveTVChannelLogoKey: URL]
        if store.needsNameKeyMigration {
            let enabled = isTMDbEnabled
            var urls: [LiveTVChannelLogoKey: URL] = [:]
            for request in requests {
                if let url = storedLogoCandidate(
                    for: request.key, nameKey: request.identity.nameKey,
                    legacyNameKey: legacyNameKey(for: request), tmdbEnabled: enabled
                )?.url {
                    urls[request.key] = url
                }
            }
            published = urls
        } else {
            published = storedLogoURLs(for: requests.map(\.identity))
        }
        if !published.isEmpty { await publish(published) }
        let access = accessProvider()
        noteAccess(access)
        guard !Task.isCancelled else { return }
        let automatic = requests.filter { $0.matchesAutomatically && store.override(for: $0.key) == nil }
        guard !automatic.isEmpty else { return }
        var prefetchedQIDs = Set<String>()
        for request in automatic {
            if case .logo? = store.wikidataMatch(for: request.identity) { continue }
            if LiveTVChannelKind.showLoopTitle(name: request.query.name, groups: request.query.groups) == nil {
                let country = LiveTVTMDbLogoMatcher.country(for: request.query)
                if let qid = LiveTVTMDbLogoMatcher.curatedWikidataQID(for: request.query, country: country) {
                    prefetchedQIDs.insert(qid)
                }
            }
            if let league = Self.sportsLeagueBadge(for: request.query) {
                prefetchedQIDs.insert(league.wikidataItem)
            }
        }
        var answers = WikidataAnswers()
        if !prefetchedQIDs.isEmpty, !Task.isCancelled {
            _ = await wikidataItems(Array(prefetchedQIDs), answers: &answers)
        }
        var tmdbLookup = LiveTVArtworkLookup<Outcome>()
        var wikiLookup = LiveTVArtworkLookup<WikidataLogoEntry>()
        var matchedFiles = Set<String>()
        var index = 0
        while index < automatic.count, !Task.isCancelled {
            let chunk = Array(automatic[index..<min(index + Self.batchSize, automatic.count)])
            index += Self.batchSize
            var deferredForeign: [DeferredForeignMatch] = []
            if access.isEnabled {
                deferredForeign = await matchTMDb(chunk, access: access, lookup: &tmdbLookup, publish: publish)
            }
            guard !Task.isCancelled else { return }
            let wdFiles = await matchWikidata(
                chunk, tmdbEnabled: access.isEnabled, lookup: &wikiLookup, answers: &answers, publish: publish)
            matchedFiles.formUnion(wdFiles)
            guard !Task.isCancelled else { return }
            if access.isEnabled, !deferredForeign.isEmpty {
                await resolveDeferredForeign(deferredForeign, publish: publish)
            }
            guard !Task.isCancelled else { return }
            let leagueFiles = await matchSportsLeagues(
                chunk, tmdbEnabled: access.isEnabled, answers: &answers, publish: publish)
            matchedFiles.formUnion(leagueFiles)
        }
        if !matchedFiles.isEmpty, !Task.isCancelled {
            await wikidata.prefetchLicences(forFiles: Array(matchedFiles))
        }
    }

    private struct DeferredForeignMatch {
        let request: LiveTVLogoRequest
        let networkID: Int
        let filePath: String
        let directoryDate: Date
    }

    private func resolveDeferredForeign(
        _ deferred: [DeferredForeignMatch],
        publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async {
        var matches: [LiveTVChannelLogoIdentity: LiveTVChannelLogoMatch] = [:]
        var urls: [LiveTVChannelLogoKey: URL] = [:]
        for item in deferred {
            if case .logo? = store.wikidataMatch(for: item.request.identity) {
                matches[item.request.identity] = .none(directoryDate: item.directoryDate)
            } else {
                matches[item.request.identity] = .network(id: item.networkID, filePath: item.filePath)
                if let url = TMDbNetworkLogoClient.imageURL(filePath: item.filePath) {
                    urls[item.request.key] = url
                }
            }
        }
        store.recordMatches(matches)
        if !urls.isEmpty, !Task.isCancelled { await publish(urls) }
    }

    private func matchSportsLeagues(
        _ automatic: [LiveTVLogoRequest], tmdbEnabled: Bool, answers: inout WikidataAnswers,
        publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async -> Set<String> {
        var byLeague: [LiveTVSportsLeague: [LiveTVLogoRequest]] = [:]
        var updates: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch] = [:]
        var urls: [LiveTVChannelLogoKey: URL] = [:]
        for request in automatic {
            if tmdbEnabled, let match = store.match(for: request.identity), !Self.isNoMatch(match) { continue }
            if case .logo? = store.wikidataMatch(for: request.identity) { continue }
            if let tag = LiveTVEventLogo.numberedTag(name: request.query.name, groups: request.query.groups),
               let url = WikidataLogoDirectory.imageURL(file: tag.file) {
                updates[request.identity] = .logo(qid: tag.qid, file: tag.file)
                urls[request.key] = url
                continue
            }
            guard let league = Self.sportsLeagueBadge(for: request.query) else { continue }
            byLeague[league, default: []].append(request)
        }
        guard !byLeague.isEmpty || !updates.isEmpty else { return [] }
        let entries = byLeague.isEmpty ? [] : await wikidataItems(byLeague.keys.map(\.wikidataItem), answers: &answers)
        for (league, requests) in byLeague {
            guard let entry = entries.first(where: { $0.qid == league.wikidataItem }),
                  let url = WikidataLogoDirectory.imageURL(file: entry.file) else { continue }
            for request in requests {
                updates[request.identity] = .logo(qid: entry.qid, file: entry.file)
                urls[request.key] = url
            }
        }
        store.recordWikidataMatches(updates)
        if !urls.isEmpty, !Task.isCancelled { await publish(urls) }
        return Set(updates.values.compactMap { if case .logo(_, let f) = $0 { f } else { nil } })
    }

    private static func sportsLeagueBadge(for query: LiveTVTMDbChannelQuery) -> LiveTVSportsLeague? {
        if LiveTVChannelKind.isEvent(name: query.name, groups: query.groups) {
            return LiveTVSportsEventParser.parse(query.name, groups: query.groups)?.league
        }
        let alternate = LiveTVTMDbLogoMatcher.alternateKey(query.name)
        let bare = LiveTVTMDbLogoMatcher.removingCarrier(alternate) ?? alternate
        return LiveTVSportsLeague.league(forTag: bare)
    }

    private static func isNoMatch(_ match: LiveTVChannelLogoMatch) -> Bool {
        if case .none = match { return true }
        return false
    }

    private func matchTMDb(
        _ automatic: [LiveTVLogoRequest], access: TMDbAccess, lookup: inout LiveTVArtworkLookup<Outcome>,
        publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async -> [DeferredForeignMatch] {
        let client = TMDbNetworkLogoClient(access: access, http: http, limiter: limiter, breaker: breaker)
        if await directory.refreshIfNeeded() == .refreshed { store.clearNegativeMatches() }
        let networks = await directory.networks()
        guard !networks.isEmpty, let refreshedAt = await directory.refreshedAt() else { return [] }
        let matcher = self.matcher(for: networks, refreshedAt: refreshedAt)
        let stillPending = automatic.filter { store.match(for: $0.identity) == nil }
        var deferred: [DeferredForeignMatch] = []

        var index = 0
        while index < stillPending.count, !Task.isCancelled {
            let batch = stillPending[index..<min(index + Self.batchSize, stillPending.count)]
            index += Self.batchSize
            var matches: [LiveTVChannelLogoIdentity: LiveTVChannelLogoMatch] = [:]
            var urls: [LiveTVChannelLogoKey: URL] = [:]
            for request in batch {
                if Task.isCancelled { break }
                guard let outcome = await outcome(for: request, matcher: matcher, client: client,
                                                  date: refreshedAt, lookup: &lookup) else { continue }
                switch outcome {
                case .matched(let id, let path):
                    matches[request.identity] = .network(id: id, filePath: path)
                    if let url = TMDbNetworkLogoClient.imageURL(filePath: path) { urls[request.key] = url }
                case .matchedShow(let id, let path):
                    matches[request.identity] = .show(id: id, filePath: path)
                    if let url = TMDbNetworkLogoClient.imageURL(filePath: path) { urls[request.key] = url }
                case .deferredForeign(let id, let path):
                    if case .logo? = store.wikidataMatch(for: request.identity) {
                        matches[request.identity] = .none(directoryDate: refreshedAt)
                    } else {
                        deferred.append(DeferredForeignMatch(
                            request: request, networkID: id, filePath: path, directoryDate: refreshedAt
                        ))
                    }
                case .unmatched:
                    matches[request.identity] = .none(directoryDate: refreshedAt)
                }
            }
            store.recordMatches(matches)
            if !urls.isEmpty, !Task.isCancelled { await publish(urls) }
        }
        return deferred
    }

    private struct WikidataAnswers {
        var lists: [String: (entries: [WikidataLogoEntry], refreshedAt: Date)?] = [:]
        var askedItems = Set<String>()
        var items: [String: WikidataLogoEntry] = [:]
    }

    private func wikidataList(
        country: String, answers: inout WikidataAnswers
    ) async -> (entries: [WikidataLogoEntry], refreshedAt: Date)? {
        if let known = answers.lists[country] { return known }
        let entries = await wikidata.channels(country: country)
        var list: (entries: [WikidataLogoEntry], refreshedAt: Date)?
        if !entries.isEmpty, let refreshedAt = await wikidata.refreshedAt(country: country) { list = (entries, refreshedAt) }
        answers.lists.updateValue(list, forKey: country)
        return list
    }

    private func wikidataItems(_ qids: [String], answers: inout WikidataAnswers) async -> [WikidataLogoEntry] {
        let new = Set(qids).subtracting(answers.askedItems)
        if !new.isEmpty {
            for entry in await wikidata.items(Array(new)) { answers.items[entry.qid] = entry }
            answers.askedItems.formUnion(new)
        }
        return Set(qids).compactMap { answers.items[$0] }
    }

    private func matchWikidata(
        _ automatic: [LiveTVLogoRequest], tmdbEnabled: Bool, lookup: inout LiveTVArtworkLookup<WikidataLogoEntry>,
        answers: inout WikidataAnswers, publish: @Sendable ([LiveTVChannelLogoKey: URL]) async -> Void
    ) async -> Set<String> {
        let pending = automatic.filter { request in
            if tmdbEnabled, let match = store.match(for: request.identity), !Self.isNoMatch(match), !tmdbLogoIsSoft(request.identity), !tmdbLogoIsMonochrome(request.identity) { return false }
            return LiveTVChannelKind.showLoopTitle(name: request.query.name, groups: request.query.groups) == nil
        }
        var byCountry: [String: [LiveTVLogoRequest]] = [:]
        var exactCurated: [(request: LiveTVLogoRequest, qid: String)] = []
        var descriptorCurated: [LiveTVChannelLogoIdentity: (request: LiveTVLogoRequest, qid: String)] = [:]
        for request in pending {
            let country = LiveTVTMDbLogoMatcher.country(for: request.query)
            if let qid = LiveTVTMDbLogoMatcher.exactCuratedWikidataQID(for: request.query, country: country) {
                exactCurated.append((request, qid))
            } else if let qid = LiveTVTMDbLogoMatcher.descriptorCuratedWikidataQID(for: request.query, country: country) {
                descriptorCurated[request.identity] = (request, qid)
            }
            guard let country, WikidataLogoDirectory.countryItems[country] != nil else { continue }
            byCountry[country, default: []].append(request)
        }
        var files = Set<String>()
        let unresolvedExact = exactCurated.filter { pair in
            if case .logo? = store.wikidataMatch(for: pair.request.identity) { return false }
            return true
        }
        if !unresolvedExact.isEmpty, !Task.isCancelled {
            let entries = await wikidataItems(unresolvedExact.map(\.qid), answers: &answers)
            let byQID = Dictionary(uniqueKeysWithValues: entries.map { ($0.qid, $0) })
            var curatedUpdates: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch] = [:]
            var curatedURLs: [LiveTVChannelLogoKey: URL] = [:]
            for pair in unresolvedExact {
                guard let entry = byQID[pair.qid] else { continue }
                curatedUpdates[pair.request.identity] = .logo(qid: entry.qid, file: entry.file)
                files.insert(entry.file)
            }
            if !curatedUpdates.isEmpty {
                store.recordWikidataMatches(curatedUpdates)
                for pair in unresolvedExact {
                    guard case .logo? = curatedUpdates[pair.request.identity], let url = storedLogoURL(for: pair.request.identity) else { continue }
                    curatedURLs[pair.request.key] = url
                }
                if !curatedURLs.isEmpty, !Task.isCancelled { await publish(curatedURLs) }
            }
        }
        var usFallbackMatcher: LiveTVWikidataLogoMatcher?
        var deferredNone: [LiveTVChannelLogoIdentity: Date] = [:]
        for country in byCountry.keys.sorted() {
            if Task.isCancelled { return files }
            guard let list = await wikidataList(country: country, answers: &answers) else { continue }
            let refreshedAt = list.refreshedAt
            let matcher = wikidataMatcher(country: country, entries: list.entries, refreshedAt: refreshedAt)
            if country == "CA", usFallbackMatcher == nil {
                if let us = await wikidataList(country: "US", answers: &answers) {
                    usFallbackMatcher = wikidataMatcher(country: "US", entries: us.entries, refreshedAt: us.refreshedAt)
                }
            }
            var updates: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch] = [:]
            var urls: [LiveTVChannelLogoKey: URL] = [:]
            for request in byCountry[country] ?? [] {
                if case .none(let date)? = store.wikidataMatch(for: request.identity), LiveTVChannelLogoStore.isSameInstant(date, orLater: refreshedAt) { continue }
                if case .logo? = store.wikidataMatch(for: request.identity) { continue }
                if let entry = matcher.match(request, country: country, date: refreshedAt, lookup: &lookup) {
                    updates[request.identity] = .logo(qid: entry.qid, file: entry.file)
                    files.insert(entry.file)
                } else if country == "CA", let usFallbackMatcher,
                          let entry = usFallbackMatcher.match(request.query, country: "US"),
                          LiveTVTMDbLogoMatcher.isCrossBorderNetwork(entry.label),
                          Self.crossBorderMatchesPrimaryLabel(queryName: request.query.name, entryLabel: entry.label) {
                    updates[request.identity] = .logo(qid: entry.qid, file: entry.file)
                    files.insert(entry.file)
                } else if descriptorCurated[request.identity] != nil {
                    deferredNone[request.identity] = refreshedAt
                } else {
                    updates[request.identity] = .none(directoryDate: refreshedAt)
                }
            }
            store.recordWikidataMatches(updates)
            for request in byCountry[country] ?? [] {
                guard case .logo? = updates[request.identity], let url = storedLogoURL(for: request.identity) else { continue }
                urls[request.key] = url
            }
            if !urls.isEmpty, !Task.isCancelled { await publish(urls) }
        }
        let unresolvedDescriptor = descriptorCurated.values.filter { pair in
            if case .logo? = store.wikidataMatch(for: pair.request.identity) { return false }
            return true
        }
        if !unresolvedDescriptor.isEmpty, !Task.isCancelled {
            let entries = await wikidataItems(unresolvedDescriptor.map(\.qid), answers: &answers)
            let byQID = Dictionary(uniqueKeysWithValues: entries.map { ($0.qid, $0) })
            var fallbackUpdates: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch] = [:]
            var fallbackURLs: [LiveTVChannelLogoKey: URL] = [:]
            for pair in unresolvedDescriptor {
                if let entry = byQID[pair.qid] {
                    fallbackUpdates[pair.request.identity] = .logo(qid: entry.qid, file: entry.file)
                    files.insert(entry.file)
                } else if let refreshedAt = deferredNone[pair.request.identity] {
                    fallbackUpdates[pair.request.identity] = .none(directoryDate: refreshedAt)
                }
            }
            if !fallbackUpdates.isEmpty {
                store.recordWikidataMatches(fallbackUpdates)
                for pair in unresolvedDescriptor {
                    guard case .logo? = fallbackUpdates[pair.request.identity], let url = storedLogoURL(for: pair.request.identity) else { continue }
                    fallbackURLs[pair.request.key] = url
                }
                if !fallbackURLs.isEmpty, !Task.isCancelled { await publish(fallbackURLs) }
            }
        }
        return files
    }

    private static func crossBorderMatchesPrimaryLabel(queryName: String, entryLabel: String) -> Bool {
        let queryKey = LiveTVTMDbLogoMatcher.collapsedKey(LiveTVTMDbLogoMatcher.alternateKey(queryName))
        let labelKey = LiveTVTMDbLogoMatcher.collapsedKey(entryLabel)
        guard !queryKey.isEmpty, !labelKey.isEmpty else { return false }
        return queryKey == labelKey || queryKey.hasPrefix(labelKey) || labelKey.hasPrefix(queryKey)
    }

    private func wikidataMatcher(
        country: String, entries: [WikidataLogoEntry], refreshedAt: Date
    ) -> LiveTVWikidataLogoMatcher {
        if let cached = wikidataMatchers[country], cached.refreshedAt == refreshedAt,
           cached.value.entries == entries { return cached.value }
        let value = LiveTVWikidataLogoMatcher(entries: entries)
        wikidataMatchers[country] = (refreshedAt, value)
        return value
    }

    private enum Outcome {
        case matched(id: Int, filePath: String)
        case matchedShow(id: Int, filePath: String)
        case deferredForeign(id: Int, filePath: String)
        case unmatched
    }

    private func outcome(
        for request: LiveTVLogoRequest, matcher: LiveTVTMDbLogoMatcher, client: TMDbNetworkLogoClient,
        date: Date, lookup: inout LiveTVArtworkLookup<Outcome>
    ) async -> Outcome? {
        if let title = LiveTVChannelKind.showLoopTitle(name: request.query.name, groups: request.query.groups) {
            do {
                guard let logo = try await client.showLogo(forTitle: title) else { return .unmatched }
                return .matchedShow(id: logo.showID, filePath: logo.filePath)
            } catch {
                return nil
            }
        }
        let candidates = matcher.candidates(for: request.query)
        guard !candidates.isEmpty else { return .unmatched }
        let key = request.artworkIdentity
        if let hit = lookup.result(for: key, date: date, candidates: candidates) { return hit }
        var confirmed: [LiveTVTMDbCandidate] = []
        var countries: [Int: String?] = [:]
        var paths: [Int: String] = [:]
        for candidate in candidates {
            guard let logo = try? await networkLogo(id: candidate.networkID, client: client) else {
                return nil
            }
            guard !logo.name.isEmpty,
                  LiveTVTMDbLogoMatcher.normalized(logo.name) == LiveTVTMDbLogoMatcher.normalized(candidate.networkName),
                  let path = logo.filePath else { continue }
            confirmed.append(candidate)
            countries[candidate.networkID] = logo.originCountry
            paths[candidate.networkID] = path
        }
        let channelCountry = LiveTVTMDbLogoMatcher.country(for: request.query)
        let result: Outcome
        if let selected = LiveTVTMDbLogoMatcher.select(
            from: confirmed, originCountries: countries,
            channelCountry: channelCountry, allowForeignExact: false
        ), let path = paths[selected.networkID] {
            result = .matched(id: selected.networkID, filePath: path)
        } else if let foreign = LiveTVTMDbLogoMatcher.select(
            from: confirmed, originCountries: countries,
            channelCountry: channelCountry, allowForeignExact: true
        ), let path = paths[foreign.networkID] {
            result = .deferredForeign(id: foreign.networkID, filePath: path)
        } else {
            return .unmatched
        }
        lookup.record(result, for: key, date: date, candidates: candidates)
        return result
    }

    private func matcher(for networks: [TMDbNetworkEntry], refreshedAt: Date) -> LiveTVTMDbLogoMatcher {
        if let matcher, matcher.refreshedAt == refreshedAt { return matcher.value }
        let value = LiveTVTMDbLogoMatcher(networks: networks)
        matcher = (refreshedAt, value)
        return value
    }

    private func noteAccess(_ access: TMDbAccess) {
        if let lastAccess, lastAccess != access {
            Task { await breaker.reset() }
        }
        lastAccess = access
        store.noteAccess(enabled: access.isEnabled)
    }

    private func networkLogo(id: Int, client: TMDbNetworkLogoClient) async throws -> TMDbNetworkLogo {
        if let stored = store.network(id: id), !(stored.name.isEmpty && stored.filePath != nil),
           !(stored.filePath != nil && stored.variantPaths == nil) { return stored }
        if let running = inFlightNetworks[id], let result = try await running.value { return result }
        let task = Task<TMDbNetworkLogo?, Error> {
            try await client.logo(forNetworkID: id)
        }
        inFlightNetworks[id] = task
        defer { inFlightNetworks[id] = nil }
        let logo = try await task.value ?? TMDbNetworkLogo(networkID: id, name: "", originCountry: nil, filePath: nil)
        store.recordNetwork(logo)
        return logo
    }

    public func searchNetworks(_ query: String, limit: Int = 20) async -> [LiveTVLogoNetworkResult] {
        await directory.search(query, limit: limit).map(LiveTVLogoNetworkResult.init(entry:))
    }

    public func networkLogo(id: Int) async -> TMDbNetworkLogo? {
        let access = accessProvider()
        guard access.isEnabled else { return store.network(id: id) }
        let client = TMDbNetworkLogoClient(access: access, http: http, limiter: limiter, breaker: breaker)
        return try? await networkLogo(id: id, client: client)
    }

    public func chooseNetwork(id: Int, for key: LiveTVChannelLogoKey) async -> URL? {
        guard let logo = await networkLogo(id: id), let url = logo.logoURL,
              store.setOverride(.tmdbNetwork(id), for: key) else { return nil }
        return url
    }

    public nonisolated func chooseURL(_ text: String, for key: LiveTVChannelLogoKey) -> URL? {
        guard let url = LiveTVChannelLogoStore.validatedURL(text),
              store.setOverride(.url(url), for: key) else { return nil }
        return url
    }

    public nonisolated func resetOverride(for identity: LiveTVChannelLogoIdentity) -> URL? {
        store.setOverride(nil, for: identity.key)
        return storedLogoURL(for: identity)
    }
}
