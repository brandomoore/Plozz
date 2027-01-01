import CoreModels
import Foundation

struct LiveTVGuideCoverage: Equatable, Sendable {
    struct Share: Equatable, Sendable {
        var matched = 0
        var total = 0
    }

    var kept = 0
    var linear = 0
    var matched = 0
    var loops = 0
    var placeholders = 0
    var radio = 0
    var replay = 0
    var foreign = 0
    var sources: [String: Int] = [:]
    var extraGuideRows: Int?
    var providerGaps: [LiveTVChannel] = []
    var byCountry: [String: Share] = [:]
    var channelsByCountry: [String: Share] = [:]
    var channelsMatched = 0
    var channelsTotal = 0
    var unmatched: [LiveTVChannel] = []
    var linearRows: [LiveTVChannel] = []

    static let reported: [(label: String, code: String)] = [("CA", "CA"), ("US", "US"), ("GB", "GB")]

    private static func isForeign(_ name: String, home: String) -> Bool {
        for tag in IPTVChannelName.split(name).tags {
            if case let .country(code) = tag { return code != home && !LiveTVGuideStationData.packageLabelCodes.contains(code) }
        }
        return false
    }

    static func measure(
        channels: [LiveTVChannel], stations: [String: [String]], stationsWithListings: Set<String>? = nil,
        extraStations: [String: [String]]? = nil, extraStationsWithListings: Set<String>? = nil,
        stationDirectory: IPTVOrgStationDirectory = .shared
    ) -> LiveTVGuideCoverage {
        var result = LiveTVGuideCoverage()
        var linear: [LiveTVChannel] = []
        var placer = LiveTVLineupClassifier()
        let readable = stationsWithListings.map { listed in stations.filter { listed.contains($0.key) } } ?? stations
        let index = LiveTVGuideStationIndex(guideChannels: readable)
        func homeCountry(of channel: LiveTVChannel) -> String? {
            if case .country(let code) = placer.placement(of: channel) { return code }
            return nil
        }
        for channel in channels {
            let kind = LiveTVChannelKind.classify(
                name: channel.name, groups: channel.categories, stations: index,
                country: homeCountry(of: channel))
            switch kind {
            case .sectionMarker: continue
            case .showLoop: result.loops += 1
            case .radio: result.radio += 1; continue
            case .event, .fast: result.placeholders += 1
            case .linear:
                if LiveTVChannelKind.showLoopTitle(name: channel.name, groups: channel.categories, includingActors: true) != nil {
                    result.loops += 1
                } else if LiveTVChannelKind.isReplaySlot(name: channel.name, groups: channel.categories, hasGuideID: channel.guideID?.isEmpty == false) {
                    result.replay += 1
                    continue
                } else if case .country(let home) = placer.placement(of: channel), isForeign(channel.name, home: home) {
                    result.foreign += 1
                    continue
                } else {
                    linear.append(channel)
                }
            }
            result.kept += 1
        }
        result.linear = linear.count
        result.linearRows = linear
        var fromExtra = Set<String>()
        if let extraStations {
            let extraReadable = extraStationsWithListings.map { listed in extraStations.filter { listed.contains($0.key) } }
                ?? extraStations
            let extraAssignments = LiveTVGuideMatcher(stationDirectory: IPTVOrgStationDirectory(stations: []))
                .matching(channels: linear, guideChannels: extraReadable, trustsGuideIDs: true).assignments
            fromExtra = Set(linear.map(\.id).filter { extraAssignments[$0] != nil })
            result.extraGuideRows = fromExtra.count
        }
        let providerCandidates = fromExtra.isEmpty ? linear : linear.filter { !fromExtra.contains($0.id) }
        let assignments = LiveTVGuideMatcher(stationDirectory: stationDirectory).matching(
            channels: providerCandidates, guideChannels: readable, trustsGuideIDs: true
        ).assignments
        var classifier = LiveTVLineupClassifier()
        var channelCovered: [String: Bool] = [:]
        var channelCountry: [String: String?] = [:]
        for channel in linear {
            var country: String?
            if case .country(let code) = classifier.placement(of: channel) { country = code }
            let providerListed = assignments[channel.id].map { stationsWithListings?.contains($0.guideChannelID) ?? true } ?? false
            let hasListings = providerListed || fromExtra.contains(channel.id)
            if hasListings {
                result.matched += 1
                if providerListed, let method = assignments[channel.id]?.method { result.sources[method.sourceLabel, default: 0] += 1 }
            } else {
                result.unmatched.append(channel)
                let namesStation = channel.guideID.map { id in stations[id] != nil && readable[id] == nil } ?? false
                if namesStation || !index.hasAnyStation(named: channel.guideName ?? channel.name, groups: channel.categories) { result.providerGaps.append(channel) }
            }
            if let country, reported.contains(where: { $0.code == country }) {
                result.byCountry[country, default: Share()].total += 1
                if hasListings { result.byCountry[country, default: Share()].matched += 1 }
            }
            let channelKey = (country ?? "") + "|" + LiveTVGuideStationIndex.RowFacts(name: channel.guideName ?? channel.name, groups: channel.categories).words.joined()
            channelCovered[channelKey] = (channelCovered[channelKey] ?? false) || hasListings
            channelCountry[channelKey] = .some(country)
        }
        for (key, covered) in channelCovered {
            result.channelsTotal += 1
            if covered { result.channelsMatched += 1 }
            if let country = channelCountry[key] ?? nil, reported.contains(where: { $0.code == country }) {
                result.channelsByCountry[country, default: Share()].total += 1
                if covered { result.channelsByCountry[country, default: Share()].matched += 1 }
            }
        }
        return result
    }

    var logLine: String {
        let countries = Self.reported.map { entry in
            let share = byCountry[entry.code] ?? Share()
            return "\(entry.label):\(share.matched)/\(share.total)"
        }.joined(separator: ",")
        let channelCountries = Self.reported.map { entry in
            let share = channelsByCountry[entry.code] ?? Share()
            return "\(entry.label):\(share.matched)/\(share.total)"
        }.joined(separator: ",")
        return "LIVE_TV event=guideCoverage kept=\(kept) linear=\(linear) matched=\(matched) byCountry=\(countries)"
            + " loops=\(loops) placeholders=\(placeholders) radio=\(radio) replay=\(replay) foreign=\(foreign) sources=\(sourcesText)"
            + " channels=\(channelsMatched)/\(channelsTotal) channelsByCountry=\(channelCountries)"
    }

    private var sourcesText: String {
        let names = ["id", "id-case", "name", "name-foreign-feed", "iptv-org"].map { "\($0):\(sources[$0] ?? 0)" }
        return (names + (extraGuideRows.map { ["extra:\($0)"] } ?? [])).joined(separator: ",")
    }

    static func logLine(
        channels: [LiveTVChannel], records: [LiveTVGuideSnapshot.GuideRecord],
        extraRecords: [LiveTVGuideSnapshot.GuideRecord]? = nil
    ) -> String? {
        let primary = stationsAndListings(records)
        guard !primary.stations.isEmpty else { return nil }
        let extra = extraRecords.map(stationsAndListings)
        return measure(
            channels: channels, stations: primary.stations, stationsWithListings: primary.withListings,
            extraStations: extra?.stations, extraStationsWithListings: extra?.withListings
        ).logLine
    }

    private static func stationsAndListings(
        _ records: [LiveTVGuideSnapshot.GuideRecord]
    ) -> (stations: [String: [String]], withListings: Set<String>) {
        var stations: [String: [String]] = [:]
        var withListings = Set<String>()
        for record in records {
            if record.type == "channel", let id = record.id { stations[id] = record.displayNames ?? [] }
            if record.type == "programme", let channel = record.channel { withListings.insert(channel) }
        }
        return (stations, withListings)
    }
}
