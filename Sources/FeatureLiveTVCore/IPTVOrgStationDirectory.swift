import Foundation
import os

public final class IPTVOrgStationDirectory: @unchecked Sendable {
    public struct GuideMapping: Sendable, Equatable {
        public let feed: String
        public let provider: LiveTVGuideProvider
        public let guideID: String
    }
    public struct Station: Sendable, Equatable {
        public let id: String
        public let country: String
        public let name: String
        public let altNames: [String]
        public let feeds: [String]
        public let callSigns: [String]
        public let guides: [String: [GuideMapping]]
    }
    private struct Snapshot: Decodable {
        let stations: [Record]
        struct Record: Decodable {
            let id: String; let country: String; let name: String; let altNames: [String]
            let feeds: [String]; let callSigns: [String]; let guides: [Mapping]
        }
        struct Mapping: Decodable { let feed: String; let provider: String; let id: String }
    }
    private struct CacheState: Sendable {
        var loaded: [String: Station]?
        var namesByCountry: [String: Set<String>]?
        var stationsByFoldedID: [String: Station]?
        var stationsByCallSign: [String: [Station]]?
    }
    private let state = OSAllocatedUnfairLock(initialState: CacheState())
    private let supplied: [String: Station]?
    public static let shared = IPTVOrgStationDirectory()

    public static func warmUp() {
        DispatchQueue.global(qos: .utility).async {
            let rows = shared.records()
            _ = shared.nameIndex(in: rows)
        }
    }

    public init() { supplied = nil }

    init(stations: [Station]) { supplied = Dictionary(uniqueKeysWithValues: stations.map { ($0.id, $0) }) }

    public func stationID(for channel: LiveTVChannel) -> IPTVOrgStationID? {
        let rows = records()
        var classifier = LiveTVLineupClassifier()
        let country = LiveTVGuideStationIndex.country(of: channel, classifier: &classifier)
        if let explicit = IPTVOrgStationID(channel.guideID), let station = lookup(explicit.channelID, in: rows),
           Self.normalizedCountry(explicit.country) == station.country, country == nil || station.country == country {
            if let feed = explicit.feedID, !station.feeds.isEmpty,
               !station.feeds.contains(where: { $0.caseInsensitiveCompare(feed) == .orderedSame }) { return nil }
            if requiresOwnFeed(channel.guideName ?? channel.name),
               let feed = explicit.feedID, feedHint(channel.guideName ?? channel.name, known: [feed]) == nil { return nil }
            if explicit.feedID == nil {
                let inferred = feedHint(channel.guideName ?? channel.name, known: station.feeds)
                if requiresOwnFeed(channel.guideName ?? channel.name), inferred == nil { return nil }
                if let inferred { return IPTVOrgStationID("\(explicit.channelID)@\(inferred)") }
            }
            return explicit
        }
        guard let country else { return nil }
        let name = channel.guideName ?? channel.name
        let key = Self.stationKey(name)
        guard !key.isEmpty else { return nil }
        var candidates = nameIndex(in: rows)[country + "|" + key] ?? []
        let facts = LiveTVGuideStationIndex.RowFacts(name: name, groups: channel.categories)
        let sign = facts.callSign?.full.uppercased()
        if let sign, key == sign {
            let signed = callSignIndex(in: rows)[sign] ?? []
            let inCountry = signed.filter { $0.country == country }
            if inCountry.count == 1 { candidates = [inCountry[0].id] }
            else if !inCountry.isEmpty { return nil }
        }
        guard candidates.count == 1, let id = candidates.first, let station = rows[id] else { return nil }
        let feed = feedHint(name, known: station.feeds)
        if requiresOwnFeed(name), feed == nil { return nil }
        return IPTVOrgStationID(feed.map { "\(id)@\($0)" } ?? id)
    }

    public func logoStationID(for channel: LiveTVChannel) -> IPTVOrgStationID? {
        if channel.guideID == nil, channel.guideName == nil, !channel.tags.isEmpty {
            let index = nameIndex(in: records())
            guard let key = LiveTVGuideStationIndex.key(of: channel.name),
                  index["CA|" + key] != nil || index["US|" + key] != nil || index["GB|" + key] != nil
                    || LiveTVTMDbLogoMatcher.isCrossBorderNetwork(channel.name, stationKey: key) else { return nil }
        }
        if let local = stationID(for: channel) { return local }
        var classifier = LiveTVLineupClassifier()
        guard LiveTVGuideStationIndex.country(of: channel, classifier: &classifier) == "CA" else { return nil }
        let name = channel.guideName ?? channel.name
        let facts = LiveTVGuideStationIndex.RowFacts(name: name, groups: channel.categories)
        guard !facts.shifted, facts.callSign == nil, LiveTVTMDbLogoMatcher.isCrossBorderNetwork(facts.cleaned) else { return nil }
        let key = Self.stationKey(name)
        let index = nameIndex(in: records())
        guard index["CA|" + key] == nil else { return nil }
        let importedKey = key == Self.stationKey("Fox News") ? Self.stationKey("Fox News Channel") : key
        guard let ids = index["US|" + importedKey], ids.count == 1, let id = ids.first else { return nil }
        return IPTVOrgStationID(id)
    }

    public func station(for stationID: IPTVOrgStationID) -> Station? { lookup(stationID.channelID, in: records()) }

    public func guideID(for stationID: IPTVOrgStationID, provider: LiveTVGuideProvider) -> String? {
        guard let station = station(for: stationID), let mappings = station.guides[provider.rawValue] else { return nil }
        if let feed = stationID.feedID {
            let selected = mappings.filter { $0.feed.caseInsensitiveCompare(feed) == .orderedSame }
            if Set(selected.map(\.guideID)).count == 1 { return selected.first?.guideID }
            let generic = mappings.filter { $0.feed == "*" }
            return Set(generic.map(\.guideID)).count == 1 ? generic.first?.guideID : nil
        }
        let ids = Set(mappings.map(\.guideID))
        return ids.count == 1 ? ids.first : nil
    }

    private func nameIndex(in rows: [String: Station]) -> [String: Set<String>] {
        state.withLock { cache in
            if let namesByCountry = cache.namesByCountry { return namesByCountry }
            var index: [String: Set<String>] = [:]
            for station in rows.values {
                for name in [station.name] + station.altNames {
                    let key = Self.stationKey(name)
                    if !key.isEmpty { index[station.country + "|" + key, default: []].insert(station.id) }
                }
            }
            cache.namesByCountry = index
            return index
        }
    }

    private func lookup(_ id: String, in rows: [String: Station]) -> Station? {
        if let exact = rows[id] { return exact }
        return state.withLock { cache in
            if cache.stationsByFoldedID == nil {
                cache.stationsByFoldedID = Dictionary(
                    rows.values.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { first, _ in first }
                )
            }
            return cache.stationsByFoldedID?[id.lowercased()]
        }
    }

    private func callSignIndex(in rows: [String: Station]) -> [String: [Station]] {
        state.withLock { cache in
            if let stationsByCallSign = cache.stationsByCallSign { return stationsByCallSign }
            var index: [String: [Station]] = [:]
            for station in rows.values {
                for sign in station.callSigns { index[sign.uppercased(), default: []].append(station) }
            }
            cache.stationsByCallSign = index
            return index
        }
    }

    private func records() -> [String: Station] {
        if let supplied { return supplied }
        return state.withLock { cache in
            if let loaded = cache.loaded { return loaded }
            let decoded: Snapshot? = {
                guard let url = Bundle.module.url(forResource: "iptv-org-stations", withExtension: "json"),
                      let data = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode(Snapshot.self, from: data)
            }()
            guard let decoded else {
                cache.loaded = [:]
                return [:]
            }
            let built = Dictionary(uniqueKeysWithValues: decoded.stations.map { row in
                var guides: [String: [GuideMapping]] = [:]
                for map in row.guides {
                    guard let provider = LiveTVGuideProvider(rawValue: map.provider) else { continue }
                    guides[provider.rawValue, default: []].append(.init(feed: map.feed, provider: provider, guideID: map.id))
                }
                let stem = String(row.id.split(separator: ".", maxSplits: 1).first ?? "")
                let parsedCallSign = LiveTVGuideStationIndex.callSign(ofStem: stem.lowercased())?.full.uppercased()
                let callSigns = Array(Set(row.callSigns + (parsedCallSign.map { [$0] } ?? []))).sorted()
                return (row.id, Station(id: row.id, country: row.country, name: row.name, altNames: row.altNames,
                                        feeds: row.feeds, callSigns: callSigns, guides: guides))
            })
            cache.loaded = built
            return built
        }
    }

    private static func normalizedCountry(_ value: String) -> String { value.uppercased() == "UK" ? "GB" : value.uppercased() }

    private static func stationKey(_ name: String) -> String {
        let facts = LiveTVGuideStationIndex.RowFacts(name: name)
        var words = facts.words
        removeFeedSuffix(from: &words, name: name)
        return LiveTVGuideStationIndex.key(of: words.joined(separator: " ")) ?? ""
    }

    private static func removeFeedSuffix(from words: inout [String], name: String) {
        if !words.isEmpty, ["east", "west", "pacific"].contains(words.last!) { words.removeLast() }
        else if LiveTVGuideStationIndex.hasPlusShift(name), words.count >= 2, words.suffix(2).first == "plus" {
            words.removeLast(2)
        }
    }

    private func feedHint(_ name: String, known: [String]) -> String? {
        let facts = LiveTVGuideStationIndex.RowFacts(name: name)
        let hint: String?
        if facts.words.last == "east" { hint = "east" }
        else if facts.words.last == "west" { hint = "west" }
        else if facts.words.last == "pacific" { hint = "pacific" }
        else if LiveTVGuideStationIndex.hasPlusShift(name) { hint = "plus" + (facts.words.last ?? "") }
        else { hint = nil }
        guard let hint else { return nil }
        let aliases: Set<String> = hint == "plus1" ? ["plus1", "1"] : [hint]
        return known.first(where: { aliases.contains($0.lowercased()) })
    }

    private func requiresOwnFeed(_ name: String) -> Bool {
        let facts = LiveTVGuideStationIndex.RowFacts(name: name)
        return ["west", "pacific"].contains(facts.words.last ?? "") || LiveTVGuideStationIndex.hasPlusShift(name)
    }
}
