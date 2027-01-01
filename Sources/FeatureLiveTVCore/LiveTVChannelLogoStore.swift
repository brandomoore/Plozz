import CoreModels
import Foundation
import MetadataKit

public struct LiveTVChannelLogoKey: Hashable, Codable, Sendable {
    public let sourceID: String
    public let channelID: String

    public init(sourceID: String, channelID: String) {
        self.sourceID = sourceID
        self.channelID = channelID
    }

    public init(channel: LiveTVChannel) {
        self.init(sourceID: channel.playlistSourceID ?? channel.source.rawValue, channelID: channel.id)
    }
}

public struct LiveTVChannelLogoIdentity: Hashable, Codable, Sendable {
    public let key: LiveTVChannelLogoKey
    public let nameKey: String

    public init(key: LiveTVChannelLogoKey, nameKey: String) {
        self.key = key
        self.nameKey = nameKey
    }

    public init(channel: LiveTVChannel) {
        self.init(key: LiveTVChannelLogoKey(channel: channel), nameKey: Self.nameKey(for: channel))
    }

    static func nameKey(for channel: LiveTVChannel) -> String {
        let groups = channel.groups ?? []
        if LiveTVChannelKind.isEvent(name: channel.name, groups: groups) {
            if let badge = LiveTVEventLogo.numberedTag(name: channel.name, groups: groups) { return "event:league:\(badge.rawValue)" }
            if let event = LiveTVSportsEventParser.parse(channel.name, groups: groups) { return "event:\(event.league.rawValue)" }
            if let broadcaster = LiveTVSportsBroadcaster.broadcaster(name: channel.name, groups: groups) {
                return "event:" + LiveTVTMDbLogoMatcher.normalized(broadcaster.displayName)
            }
        }
        guard channel.source == .iptv else {
            return LiveTVTMDbLogoMatcher.normalized(LiveTVTMDbLogoMatcher.primaryKey(channel.name))
        }
        return canonicalNameKeyMemo.nameKey(name: channel.name, groups: channel.categories)
    }

    static func legacyNameKey(for channel: LiveTVChannel) -> String {
        LiveTVTMDbLogoMatcher.normalized(LiveTVTMDbLogoMatcher.primaryKey(channel.name))
    }

    private static let canonicalNameKeyMemo = CanonicalNameKeyMemo()
}

private final class CanonicalNameKeyMemo: @unchecked Sendable {
    private struct Input: Hashable {
        let name: String
        let groups: [String]
    }

    static let capacity = 16_384
    private let lock = NSLock()
    private var table: [Input: String] = [:]

    func nameKey(name: String, groups: [String]) -> String {
        let input = Input(name: name, groups: groups)
        lock.lock()
        if let hit = table[input] { lock.unlock(); return hit }
        lock.unlock()
        var canonical = name
        for _ in 0..<3 {
            let next = IPTVChannelName.split(canonical, groups: groups).name
            if next == canonical { break }
            canonical = next
        }
        let key = LiveTVTMDbLogoMatcher.normalized(LiveTVTMDbLogoMatcher.primaryKey(canonical))
        lock.lock()
        if table.count >= Self.capacity { table.removeAll(keepingCapacity: true) }
        table[input] = key
        lock.unlock()
        return key
    }
}

public enum LiveTVChannelLogoOverride: Codable, Equatable, Sendable {
    case tmdbNetwork(Int)
    case url(URL)
}

public enum LiveTVChannelLogoMatch: Codable, Equatable, Sendable {
    case network(id: Int, filePath: String)
    case show(id: Int, filePath: String)
    case none(directoryDate: Date)
}

public enum LiveTVWikidataLogoMatch: Codable, Equatable, Sendable {
    case logo(qid: String, file: String)
    case none(directoryDate: Date)
}

public final class LiveTVChannelLogoStore: @unchecked Sendable {
    public static let maximumURLLength = 4_096
    static let version = 2
    static let matcherVersion = 5
    private static let invalidatedLegacyQIDs: Set<String> = [
        "Q15995586",
        "Q1032175",
        "Q3045680"   // E! France item carries Bravo 2024.svg on Wikidata
    ]
    private static func isInvalidatedLegacyMatch(qid: String, nameKey: String) -> Bool {
        if invalidatedLegacyQIDs.contains(qid) { return true }
        switch qid {
        case "Q100976339": return nameKey == "thefirst48"
        case "Q4238694": return nameKey == "ktv"
        case "Q2023537": return nameKey == "event:max"
        case "Q1325023": return !nameKey.hasPrefix("superchannel")
        case "Q249892": return nameKey == "max"
        case "Q5864523": return nameKey == "fueltv"
        case "Q2877016": return nameKey == "bfm"
        case "Q8045983": return nameKey.hasPrefix("spectrumnews")
        case "Q75776": return nameKey.hasPrefix("foxsports") && nameKey != "foxsports"
        default: return false
        }
    }

    private struct OverrideRecord: Codable {
        let key: LiveTVChannelLogoKey
        let value: LiveTVChannelLogoOverride
    }

    private struct MatchRecord: Codable {
        let key: LiveTVChannelLogoKey
        let nameKey: String
        let value: LiveTVChannelLogoMatch
    }

    private struct StoredMatch: Equatable {
        let nameKey: String
        let value: LiveTVChannelLogoMatch
    }

    private struct WikidataMatchRecord: Codable {
        let key: LiveTVChannelLogoKey
        let nameKey: String
        let value: LiveTVWikidataLogoMatch
    }

    private struct StoredWikidataMatch: Equatable {
        let nameKey: String
        let value: LiveTVWikidataLogoMatch
    }

    private struct ModifiedRecord: Codable {
        let key: LiveTVChannelLogoKey
        let at: Int64
    }

    private struct Document: Codable {
        var version = LiveTVChannelLogoStore.version
        var overrides: [OverrideRecord] = []
        var matches: [MatchRecord] = []
        var networks: [TMDbNetworkLogo] = []
        var accessWasEnabled = false
        var modified: [ModifiedRecord]? = nil
        var wikidataMatches: [WikidataMatchRecord]? = nil
    }

    private struct Row: Codable {
        var s: Int
        var c: String
        var m: Int64?
        var o: LiveTVChannelLogoOverride?
        var n: String?
        var k: Int?
        var i: Int?
        var p: String?
        var d: Double?
        var wn: String?
        var wk: Int?
        var wq: String?
        var wf: String?
        var wd: Double?
        var l: Int?
    }

    private struct ImageRow: Codable {
        var u: String
        var w: Int?
        var h: Int?
        var c: Int?
        var l: Int?
    }

    private struct ImageMeasure: Equatable {
        var size: StoredIconSize?
        var colour: Int8?
        var lastSeen: Int?
    }

    private enum StoredIconSize: Equatable {
        case vector
        case raster(width: Int, height: Int)
        case unmeasurable
    }

    private struct CompactDocument: Codable {
        var version = LiveTVChannelLogoStore.version
        var matcherVersion: Int? = LiveTVChannelLogoStore.matcherVersion
        var sources: [String] = []
        var rows: [Row] = []
        var networks: [TMDbNetworkLogo] = []
        var accessWasEnabled = false
        var images: [ImageRow]? = nil
    }

    private struct Snapshot {
        var overrides: [LiveTVChannelLogoKey: LiveTVChannelLogoOverride]
        var matches: [LiveTVChannelLogoKey: StoredMatch]
        var wikidata: [LiveTVChannelLogoKey: StoredWikidataMatch]
        var modified: [LiveTVChannelLogoKey: Int64]
        var lastSeen: [LiveTVChannelLogoKey: Int]
        var images: [URL: ImageMeasure]
        var networks: [TMDbNetworkLogo]
        var accessWasEnabled: Bool

        func encoded() throws -> Data {
            var sourceIndex: [String: Int] = [:]
            var rows: [Int: [Row]] = [:]
            var document = CompactDocument(accessWasEnabled: accessWasEnabled)
            func index(_ key: LiveTVChannelLogoKey) -> Int {
                if let known = sourceIndex[key.sourceID] { return known }
                document.sources.append(key.sourceID)
                sourceIndex[key.sourceID] = document.sources.count - 1
                return document.sources.count - 1
            }
            var byKey: [LiveTVChannelLogoKey: Row] = [:]
            byKey.reserveCapacity(matches.count)
            func row(_ key: LiveTVChannelLogoKey) -> Row { byKey[key] ?? Row(s: index(key), c: key.channelID, m: modified[key], l: lastSeen[key]) }
            for (key, value) in overrides { var r = row(key); r.o = value; byKey[key] = r }
            for (key, stored) in matches {
                var r = row(key)
                r.n = stored.nameKey
                switch stored.value {
                case .network(let id, let path): r.k = 0; r.i = id; r.p = path
                case .show(let id, let path): r.k = 1; r.i = id; r.p = path
                case .none(let date): r.k = 2; r.d = date.timeIntervalSince1970
                }
                byKey[key] = r
            }
            for (key, stored) in wikidata {
                var r = row(key)
                r.wn = stored.nameKey
                switch stored.value {
                case .logo(let qid, let file): r.wk = 0; r.wq = qid; r.wf = file
                case .none(let date): r.wk = 1; r.wd = date.timeIntervalSince1970
                }
                byKey[key] = r
            }
            for r in byKey.values { rows[r.s, default: []].append(r) }
            document.rows = rows.keys.sorted().flatMap { source in
                (rows[source] ?? []).sorted { $0.c < $1.c }
            }
            document.networks = networks.sorted { $0.networkID < $1.networkID }
            document.images = images.map { url, measure in
                var row = ImageRow(u: url.absoluteString, l: measure.lastSeen)
                switch measure.size {
                case .vector?: row.w = -1; row.h = 0
                case .raster(let width, let height)?: row.w = width; row.h = height
                case .unmeasurable?: row.w = 0; row.h = 0
                case nil: break
                }
                row.c = measure.colour.map(Int.init)
                return row
            }.sorted { $0.u < $1.u }
            return try JSONEncoder().encode(document)
        }
    }

    private let fileURL: URL
    private let lock = NSLock()
    private var overrides: [LiveTVChannelLogoKey: LiveTVChannelLogoOverride] = [:]
    private var matches: [LiveTVChannelLogoKey: StoredMatch] = [:]
    private var networks: [Int: TMDbNetworkLogo] = [:]
    private var accessWasEnabled = false
    private var migratingNameKeys = false
    private var modified: [LiveTVChannelLogoKey: Int64] = [:]
    private var wikidataMatches: [LiveTVChannelLogoKey: StoredWikidataMatch] = [:]
    private var lastSeen: [LiveTVChannelLogoKey: Int] = [:]
    private var images: [URL: ImageMeasure] = [:]
    private let now: @Sendable () -> Date
    private let writeDelay: TimeInterval
    private let batchDelay: TimeInterval
    private let writeQueue = DispatchQueue(label: "com.plozz.livetv.logo-store", qos: .utility)
    private var dirty = false
    private var writeScheduled = false
    private var scheduleToken = 0
    private var scheduledDeadline: DispatchTime?
    private var writes = 0
    private var wroteOnMain = false
    var writeCount: Int { lock.withLock { writes } }
    var lastWriteWasOnMainThread: Bool { lock.withLock { wroteOnMain } }
    public private(set) var isLoaded = true
    public var onLocalChange: (@Sendable () -> Void)? {
        get { lock.withLock { changeHandler } }
        set { lock.withLock { changeHandler = newValue } }
    }
    private var changeHandler: (@Sendable () -> Void)?
    private var choicesRevision = 0

    public var artworkChoicesRevision: Int { lock.withLock { choicesRevision } }

    public static let didResolveArtworkChoices = Notification.Name("LiveTVChannelLogoStoreDidResolveArtworkChoices")

    public static let didApplyRemoteChangesNotification = Notification.Name("LiveTVChannelLogoStoreDidApplyRemoteChanges")

    public init(
        fileURL: URL, writeDelay: TimeInterval = 3, batchDelay: TimeInterval = 30, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fileURL = fileURL
        self.writeDelay = writeDelay
        self.batchDelay = batchDelay
        self.now = now
        if FileManager.default.fileExists(atPath: fileURL.path) { isLoaded = false }
        if let data = try? Data(contentsOf: fileURL), load(data) { isLoaded = true }
    }

    private func load(_ data: Data) -> Bool {
        struct Header: Decodable { let version: Int }
        guard let version = (try? JSONDecoder().decode(Header.self, from: data))?.version else { return false }
        if version == Self.version, let document = try? JSONDecoder().decode(CompactDocument.self, from: data) {
            let staleMatcher = (document.matcherVersion ?? 1) < Self.matcherVersion
            for row in document.rows where document.sources.indices.contains(row.s) {
                let key = LiveTVChannelLogoKey(sourceID: document.sources[row.s], channelID: row.c)
                if let value = row.o { overrides[key] = value }
                if let nameKey = row.n, let kind = row.k {
                    switch kind {
                    case 0: if let id = row.i, let path = row.p { matches[key] = StoredMatch(nameKey: nameKey, value: .network(id: id, filePath: path)) }
                    case 1: if let id = row.i, let path = row.p { matches[key] = StoredMatch(nameKey: nameKey, value: .show(id: id, filePath: path)) }
                    default:
                        if !staleMatcher {
                            matches[key] = StoredMatch(nameKey: nameKey, value: .none(directoryDate: Date(timeIntervalSince1970: row.d ?? 0)))
                        }
                    }
                }
                if let nameKey = row.wn, let kind = row.wk {
                    if kind == 0, let qid = row.wq, let file = row.wf {
                        if !(staleMatcher && Self.isInvalidatedLegacyMatch(qid: qid, nameKey: nameKey)) {
                            wikidataMatches[key] = StoredWikidataMatch(nameKey: nameKey, value: .logo(qid: qid, file: file))
                        }
                    } else if kind == 1, !staleMatcher {
                        wikidataMatches[key] = StoredWikidataMatch(
                            nameKey: nameKey, value: .none(directoryDate: Date(timeIntervalSince1970: row.wd ?? 0)))
                    }
                }
                if let stamp = row.m { modified[key] = stamp }
                if let day = row.l { lastSeen[key] = day }
            }
            for row in document.images ?? [] {
                guard let url = URL(string: row.u) else { continue }
                var measure = ImageMeasure(lastSeen: row.l)
                if let width = row.w {
                    measure.size = width < 0 ? .vector : width == 0 ? .unmeasurable : .raster(width: width, height: row.h ?? 0)
                }
                measure.colour = row.c.map { Int8($0) }
                images[url] = measure
            }
            networks = Dictionary(document.networks.map { ($0.networkID, $0) }, uniquingKeysWith: { $1 })
            accessWasEnabled = document.accessWasEnabled
            migratingNameKeys = staleMatcher
            return true
        }
        if version == 1, let document = try? JSONDecoder().decode(Document.self, from: data) {
            modified = Dictionary((document.modified ?? []).map { ($0.key, $0.at) }, uniquingKeysWith: { $1 })
            wikidataMatches = Dictionary(
                (document.wikidataMatches ?? []).map { ($0.key, StoredWikidataMatch(nameKey: $0.nameKey, value: $0.value)) },
                uniquingKeysWith: { $1 })
            overrides = Dictionary(document.overrides.map { ($0.key, $0.value) }, uniquingKeysWith: { $1 })
            matches = Dictionary(document.matches.map { ($0.key, StoredMatch(nameKey: $0.nameKey, value: $0.value)) }, uniquingKeysWith: { $1 })
            networks = Dictionary(document.networks.map { ($0.networkID, $0) }, uniquingKeysWith: { $1 })
            accessWasEnabled = document.accessWasEnabled
            migratingNameKeys = true
            return true
        }
        return false
    }

    func sidecarURL(named name: String) -> URL { fileURL.deletingLastPathComponent().appendingPathComponent(name) }

    public static func defaultFileURL() -> URL {
        let base = PlozzLocalStorage.baseDirectory()
        return base.appendingPathComponent("Plozz", isDirectory: true)
            .appendingPathComponent("LiveTVLogos", isDirectory: true)
            .appendingPathComponent("channel-logos.json")
    }

    public static func validatedURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maximumURLLength,
              let url = URL(string: trimmed), isValid(url) else { return nil }
        return url
    }

    public static func isValid(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.absoluteString.count <= maximumURLLength,
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return false }
        return true
    }

    public func override(for key: LiveTVChannelLogoKey) -> LiveTVChannelLogoOverride? {
        lock.withLock { overrides[key] }
    }

    func hasAutomaticLogo(for key: LiveTVChannelLogoKey, tmdbEnabled: Bool) -> Bool {
        lock.withLock {
            if case .logo? = wikidataMatches[key]?.value { return true }
            guard tmdbEnabled, let match = matches[key]?.value else { return false }
            if case .none = match { return false }
            return true
        }
    }

    var needsNameKeyMigration: Bool { lock.withLock { migratingNameKeys } }

    public func match(for key: LiveTVChannelLogoKey, nameKey: String?) -> LiveTVChannelLogoMatch? {
        match(for: key, nameKey: nameKey, legacyNameKey: nil)
    }

    func match(for key: LiveTVChannelLogoKey, nameKey: String?, legacyNameKey: String?) -> LiveTVChannelLogoMatch? {
        lock.withLock {
            guard let stored = matches[key] else { return nil }
            guard let nameKey else { return stored.value }
            if stored.nameKey == nameKey { return stored.value }
            if migratingNameKeys, let legacyNameKey, stored.nameKey == legacyNameKey {
                matches[key] = StoredMatch(nameKey: nameKey, value: stored.value)
                markDirty()
                return stored.value
            }
            return nil
        }
    }

    public func match(for identity: LiveTVChannelLogoIdentity) -> LiveTVChannelLogoMatch? {
        match(for: identity.key, nameKey: identity.nameKey)
    }

    public func wikidataMatch(for key: LiveTVChannelLogoKey, nameKey: String?) -> LiveTVWikidataLogoMatch? {
        wikidataMatch(for: key, nameKey: nameKey, legacyNameKey: nil)
    }

    func wikidataMatch(for key: LiveTVChannelLogoKey, nameKey: String?, legacyNameKey: String?) -> LiveTVWikidataLogoMatch? {
        lock.withLock {
            guard let stored = wikidataMatches[key] else { return nil }
            guard let nameKey else { return stored.value }
            if stored.nameKey == nameKey { return stored.value }
            if migratingNameKeys, let legacyNameKey, stored.nameKey == legacyNameKey {
                wikidataMatches[key] = StoredWikidataMatch(nameKey: nameKey, value: stored.value)
                markDirty()
                return stored.value
            }
            return nil
        }
    }

    public func wikidataMatch(for identity: LiveTVChannelLogoIdentity) -> LiveTVWikidataLogoMatch? {
        wikidataMatch(for: identity.key, nameKey: identity.nameKey)
    }

    public func network(id: Int) -> TMDbNetworkLogo? {
        lock.withLock { networks[id] }
    }

    public func hasOverride(_ key: LiveTVChannelLogoKey) -> Bool {
        lock.withLock { overrides[key] != nil }
    }

    @discardableResult
    public func setOverride(_ value: LiveTVChannelLogoOverride?, for key: LiveTVChannelLogoKey) -> Bool {
        if case .url(let url)? = value, !Self.isValid(url) { return false }
        commit(urgent: true) {
            guard overrides[key] != value else { return [] }
            overrides[key] = value
            return [key]
        }
        return true
    }

    public static func isSameInstant(_ stored: Date, orLater listDate: Date) -> Bool {
        stored.addingTimeInterval(1) >= listDate
    }

    private static func isSameOutcome(_ old: StoredMatch?, _ new: StoredMatch) -> Bool {
        guard let old, old.nameKey == new.nameKey else { return false }
        if case .none(let a) = old.value, case .none(let b) = new.value { return abs(a.timeIntervalSince(b)) < 1 }
        return old.value == new.value
    }

    private static func isSameOutcome(_ old: StoredWikidataMatch?, _ new: StoredWikidataMatch) -> Bool {
        guard let old, old.nameKey == new.nameKey else { return false }
        if case .none(let a) = old.value, case .none(let b) = new.value { return abs(a.timeIntervalSince(b)) < 1 }
        return old.value == new.value
    }

    @discardableResult
    public func recordMatches(_ updates: [LiveTVChannelLogoIdentity: LiveTVChannelLogoMatch]) -> Bool {
        guard !updates.isEmpty else { return true }
        commit {
            var changed = Set<LiveTVChannelLogoKey>()
            for (identity, value) in updates {
                let stored = StoredMatch(nameKey: identity.nameKey, value: value)
                guard !Self.isSameOutcome(matches[identity.key], stored) else { continue }
                matches[identity.key] = stored
                changed.insert(identity.key)
            }
            return changed
        }
        return true
    }

    @discardableResult
    public func recordWikidataMatches(_ updates: [LiveTVChannelLogoIdentity: LiveTVWikidataLogoMatch]) -> Bool {
        guard !updates.isEmpty else { return true }
        commit {
            var changed = Set<LiveTVChannelLogoKey>()
            for (identity, value) in updates {
                let stored = StoredWikidataMatch(nameKey: identity.nameKey, value: value)
                guard !Self.isSameOutcome(wikidataMatches[identity.key], stored) else { continue }
                wikidataMatches[identity.key] = stored
                changed.insert(identity.key)
            }
            return changed
        }
        return true
    }

    @discardableResult
    public func recordNetwork(_ logo: TMDbNetworkLogo) -> Bool {
        commit {
            guard networks[logo.networkID] != logo else { return [] }
            networks[logo.networkID] = logo
            return nil
        }
        return true
    }

    @discardableResult
    public func clearNegativeMatches() -> Int {
        var cleared = 0
        commit {
            let stale = matches.filter { if case .none = $0.value.value { true } else { false } }.keys
            cleared = stale.count
            for key in stale { matches[key] = nil }
            return Set(stale)
        }
        return cleared
    }

    @discardableResult
    public func noteAccess(enabled: Bool) -> Bool {
        var becameEnabled = false
        commit {
            guard accessWasEnabled != enabled else { return [] }
            becameEnabled = enabled
            accessWasEnabled = enabled
            guard enabled else { return nil }
            let stale = matches.filter { if case .none = $0.value.value { true } else { false } }.keys
            for key in stale { matches[key] = nil }
            return stale.isEmpty ? nil : Set(stale)
        }
        return becameEnabled
    }

    @discardableResult
    public func removeSource(_ sourceID: String) -> Bool {
        commit(urgent: true) {
            var changed = Set<LiveTVChannelLogoKey>()
            for key in overrides.keys where key.sourceID == sourceID { overrides[key] = nil; changed.insert(key) }
            for key in matches.keys where key.sourceID == sourceID { matches[key] = nil; changed.insert(key) }
            for key in wikidataMatches.keys where key.sourceID == sourceID { wikidataMatches[key] = nil; changed.insert(key) }
            for key in lastSeen.keys where key.sourceID == sourceID { lastSeen[key] = nil }
            return changed
        }
        return true
    }

    public static let lineupGraceDays = 30
    static let restampDays = 7

    @discardableResult
    public func noteCompleteLineup(channelIDsBySource: [String: Set<String>], iconURLs: Set<URL> = []) -> Int {
        lock.withLock {
            let today = Int(now().timeIntervalSince1970 / 86_400)
            var changed = false
            var stale: [LiveTVChannelLogoKey] = []
            func visit(_ key: LiveTVChannelLogoKey) {
                guard let ids = channelIDsBySource[key.sourceID] else { return }
                let seen = lastSeen[key]
                if ids.contains(key.channelID) {
                    if seen == nil || today - seen! >= Self.restampDays { lastSeen[key] = today; changed = true }
                } else if let seen {
                    if today - seen > Self.lineupGraceDays { stale.append(key) }
                } else {
                    lastSeen[key] = today
                    changed = true
                }
            }
            for key in matches.keys { visit(key) }
            for key in wikidataMatches.keys where matches[key] == nil { visit(key) }
            for key in stale {
                matches[key] = nil
                wikidataMatches[key] = nil
                lastSeen[key] = nil
                if overrides[key] == nil { modified[key] = nil }
            }
            if !iconURLs.isEmpty {
                for (url, measure) in images where measure.size != nil {
                    if iconURLs.contains(url) {
                        if measure.lastSeen == nil || today - measure.lastSeen! >= Self.restampDays {
                            images[url]?.lastSeen = today
                            changed = true
                        }
                    } else if let seen = measure.lastSeen {
                        if today - seen > Self.lineupGraceDays {
                            images[url]?.size = nil
                            if images[url]?.colour == nil { images[url] = nil }
                            changed = true
                        }
                    } else {
                        images[url]?.lastSeen = today
                        changed = true
                    }
                }
            }
            if changed || !stale.isEmpty { markDirty() }
            return stale.count
        }
    }

    public func iconSize(for url: URL) -> LiveTVLogoSize?? {
        lock.withLock {
            switch images[url]?.size {
            case nil: nil
            case .vector?: .some(.vector)
            case .raster(let width, let height)?: .some(.raster(width: width, height: height))
            case .unmeasurable?: .some(nil)
            }
        }
    }

    public func noteDrawableArtworkChanged() {
        lock.withLock { choicesRevision &+= 1 }
    }

    public func recordIconSizes(_ sizes: [URL: LiveTVLogoSize?]) {
        guard !sizes.isEmpty else { return }
        lock.withLock {
            var changed = false
            for (url, size) in sizes {
                let stored: StoredIconSize
                switch size {
                case .vector?: stored = .vector
                case .raster(let width, let height)?: stored = .raster(width: width, height: height)
                case nil: stored = .unmeasurable
                }
                guard images[url]?.size != stored else { continue }
                images[url, default: ImageMeasure()].size = stored
                if images[url]?.lastSeen == nil { images[url]?.lastSeen = Int(now().timeIntervalSince1970 / 86_400) }
                changed = true
            }
            if changed { markDirty() }
        }
    }

    public func isMonochrome(_ url: URL) -> Bool?? {
        lock.withLock {
            switch images[url]?.colour {
            case nil: nil
            case 0?: .some(false)
            case 1?: .some(true)
            default: .some(nil)
            }
        }
    }

    public func recordMonochrome(_ value: Bool?, for url: URL) {
        lock.withLock {
            let code: Int8 = value == nil ? 2 : value! ? 1 : 0
            guard images[url]?.colour != code else { return }
            images[url, default: ImageMeasure()].colour = code
            markDirty()
        }
    }

    private func commit(urgent: Bool = false, _ change: () -> Set<LiveTVChannelLogoKey>?) {
        let handler: (@Sendable () -> Void)? = lock.withLock {
            guard let changedKeys = change() else {
                markDirty(urgent: urgent)
                return nil
            }
            guard !changedKeys.isEmpty else { return nil }
            choicesRevision &+= 1
            let stamp = Int64(now().timeIntervalSince1970 * 1_000)
            for key in changedKeys {
                modified[key] = overrides[key] != nil || matches[key] != nil || wikidataMatches[key] != nil ? stamp : nil
            }
            markDirty(urgent: urgent)
            return changeHandler
        }
        handler?()
    }

    private func markDirty(urgent: Bool = false) {
        dirty = true
        let deadline = DispatchTime.now() + (urgent ? writeDelay : batchDelay)
        if writeScheduled {
            guard urgent, let scheduledDeadline, deadline < scheduledDeadline else { return }
            scheduleToken += 1
        }
        writeScheduled = true
        scheduledDeadline = deadline
        let token = scheduleToken
        LiveTVTimer.after(deadline: deadline, on: writeQueue) { [self] in performWrite(scheduledWith: token) }
    }

    public func requestWrite() {
        lock.withLock { if dirty { markDirty(urgent: true) } }
    }

    public func flush() {
        writeQueue.sync { performWrite(scheduledWith: nil) }
    }

    private func performWrite(scheduledWith token: Int?) {
        let snapshot: Snapshot? = lock.withLock {
            if let token, token != scheduleToken { return nil }
            scheduleToken += 1
            writeScheduled = false
            scheduledDeadline = nil
            guard dirty else { return nil }
            dirty = false
            return Snapshot(
                overrides: overrides, matches: matches, wikidata: wikidataMatches, modified: modified,
                lastSeen: lastSeen, images: images,
                networks: Array(networks.values), accessWasEnabled: accessWasEnabled)
        }
        guard let snapshot else { return }
        var written = false
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try snapshot.encoded().write(to: fileURL, options: .atomic)
            written = true
        } catch {
            lock.withLock { dirty = true }
        }
        if written {
            lock.withLock {
                writes += 1
                if token != nil { wroteOnMain = Thread.isMainThread }
            }
        }
    }

    struct SyncItem {
        let key: LiveTVChannelLogoKey
        let override: LiveTVChannelLogoOverride?
        let match: (nameKey: String, value: LiveTVChannelLogoMatch)?
        let wikidata: (nameKey: String, value: LiveTVWikidataLogoMatch)?
        let modified: Int64
        let networkPath: String?
    }

    func syncSnapshot() -> [SyncItem] {
        lock.withLock {
            Set(overrides.keys).union(matches.keys).union(wikidataMatches.keys).map { key in
                var path: String?
                if case .tmdbNetwork(let id)? = overrides[key] { path = networks[id]?.filePath }
                return SyncItem(
                    key: key, override: overrides[key], match: matches[key].map { ($0.nameKey, $0.value) },
                    wikidata: wikidataMatches[key].map { ($0.nameKey, $0.value) },
                    modified: modified[key] ?? 0, networkPath: path
                )
            }
        }
    }

    @discardableResult
    func applySynced(
        key: LiveTVChannelLogoKey, override: LiveTVChannelLogoOverride?, networkPath: String?,
        match: (nameKey: String, value: LiveTVChannelLogoMatch)?,
        wikidata: (nameKey: String, value: LiveTVWikidataLogoMatch)?, modifiedAt: Int64?
    ) -> Bool {
        lock.withLock {
            if let modifiedAt, let local = modified[key], local > modifiedAt,
               overrides[key] != nil || matches[key] != nil || wikidataMatches[key] != nil { return false }
            let newMatch = match.map { StoredMatch(nameKey: $0.nameKey, value: $0.value) }
            let newWikidata = wikidata.map { StoredWikidataMatch(nameKey: $0.nameKey, value: $0.value) }
            var changed = overrides[key] != override || matches[key] != newMatch || wikidataMatches[key] != newWikidata
            overrides[key] = override
            matches[key] = newMatch
            wikidataMatches[key] = newWikidata
            if case .tmdbNetwork(let id)? = override, let networkPath, networks[id]?.filePath == nil {
                networks[id] = TMDbNetworkLogo(networkID: id, name: "", originCountry: nil, filePath: networkPath)
                changed = true
            }
            modified[key] = override != nil || newMatch != nil || newWikidata != nil ? modifiedAt : nil
            if changed {
                choicesRevision &+= 1
                markDirty(urgent: true)
            }
            return changed
        }
    }
}


struct LiveTVStableHash {
    private(set) var value: UInt64 = 0xcbf29ce484222325

    mutating func add(_ text: String) {
        for byte in text.utf8 { value = (value ^ UInt64(byte)) &* 0x100000001b3 }
        value = (value ^ 0xff) &* 0x100000001b3
    }
}
