import Foundation

struct LiveTVGuideCallSignTable: Sendable {
    struct Station: Sendable {
        let ids: [String]
        let network: String?
        let nameWords: Set<String>
        let idNamesSign: Bool
    }

    enum Answer: Equatable, Sendable {
        case unknown
        case refused
        case station(ids: [String])
    }

    private var stations: [String: [Station]] = [:]
    private var subchannelsByBase: [String: [Station]] = [:]
    private var localsByNetworkCity: [String: [String]] = [:]
    private var localsByNetworkCityState: [String: [String]] = [:]
    private var statesByCity: [String: Set<String>] = [:]
    private var knownBases: Set<String> = []
    private(set) var ambiguousStemCount = 0

    var isEmpty: Bool { knownBases.isEmpty }

    init(guideChannels: [String: [String]]) {
        var feeds: [String: (sign: LiveTVGuideStationIndex.CallSign, network: String?, market: LiveTVCallSignData.LocalMarket?, words: Set<String>, idNamesSign: Bool, ids: [(rank: Int, id: String)])] = [:]
        var conflicted = Set<String>()
        for (id, names) in guideChannels {
            guard let parts = LiveTVCallSignData.idParts(of: id), parts.isUS else { continue }
            let market = names.lazy.compactMap(LiveTVCallSignData.localMarket(inDisplayName:)).first
            if let market { statesByCity[market.city, default: []].insert(market.state) }
            guard let rank = LiveTVCallSignData.feedRank[parts.feed ?? ""] else {
                if let sign = names.lazy.compactMap(LiveTVCallSignData.callSign(inDisplayName:)).first
                    ?? LiveTVCallSignData.callSign(ofStationID: parts.stem) { knownBases.insert(sign.base) }
                continue
            }
            let fromName = names.lazy.compactMap(LiveTVCallSignData.callSign(inDisplayName:)).first
            let fromID = LiveTVCallSignData.callSign(ofStationID: parts.stem)
            let sign: LiveTVGuideStationIndex.CallSign
            switch (fromName, fromID) {
            case (nil, let id?): sign = id
            case (let name?, nil): sign = name
            case (nil, nil): continue
            case let (name?, id?):
                if name.full == name.base, id.full != id.base {
                    for base in [name.base, id.base] { knownBases.insert(base) }
                    conflicted.insert(parts.stem)
                    continue
                }
                sign = name
            }
            knownBases.insert(sign.base)
            let network = names.first(where: { LiveTVCallSignData.callSign(inDisplayName: $0) != nil })
                .flatMap(LiveTVCallSignData.network(inDisplayName:))
                ?? (fromID != nil ? names.compactMap(LiveTVCallSignData.network(inDisplayName:)).first : nil)
            var entry = feeds[parts.stem] ?? (sign, network, market, Set(names.flatMap(LiveTVGuideStationIndex.words(of:))), fromID?.base == sign.base && fromID?.full == sign.full, [])
            if entry.market == nil, let market { entry.market = market }
            entry.ids.append((rank, id))
            feeds[parts.stem] = entry
        }
        var marketByCity: [String: [[String]]] = [:]
        var marketByCityState: [String: [[String]]] = [:]
        for (stem, entry) in feeds where !conflicted.contains(stem) {
            let ordered = entry.ids.sorted { ($0.rank, $0.id) < ($1.rank, $1.id) }.map(\.id)
            stations[entry.sign.full, default: []].append(Station(ids: ordered, network: entry.network, nameWords: entry.words, idNamesSign: entry.idNamesSign))
            if let market = entry.market {
                marketByCity["\(market.network)|\(market.city)", default: []].append(ordered)
                marketByCityState["\(market.network)|\(market.city)|\(market.state)", default: []].append(ordered)
            }
        }
        for (key, claimants) in marketByCity where claimants.count == 1 { localsByNetworkCity[key] = claimants[0] }
        for (key, claimants) in marketByCityState where claimants.count == 1 { localsByNetworkCityState[key] = claimants[0] }
        for (key, claimants) in stations where claimants.count > 1 {
            let own = claimants.filter(\.idNamesSign)
            if own.count == 1 { stations[key] = own } else {
                ambiguousStemCount += claimants.count
                stations[key] = nil
            }
        }
        for (key, list) in stations {
            guard let station = list.first, let dt = key.range(of: "dt"), dt.lowerBound > key.startIndex else { continue }
            let base = String(key[..<dt.lowerBound])
            subchannelsByBase[base, default: []].append(station)
        }
    }

    func freeCallSignAnswer(words: [String], rowNetworks: Set<String>) -> Answer {
        var candidate: (word: String, station: Station)?
        for word in words where word.utf8.count == 3 || word.utf8.count == 4 {
            guard let first = word.utf8.first, first == 0x6B || first == 0x77,
                  let station = stations[word]?.first, !LiveTVGuideStationData.unbracketedNotCallSigns.contains(word.uppercased()) else { continue }
            if candidate != nil { return .unknown }
            candidate = (word, station)
        }
        guard let (word, station) = candidate else { return .unknown }
        for other in words where other != word {
            guard other.first?.isNumber != true, !(other.count > 1 && other.dropFirst().allSatisfy(\.isNumber)),
                  !LiveTVCallSignData.fillerWords.contains(other),
                  LiveTVCallSignData.networks[other] == nil, !station.nameWords.contains(other) else { continue }
            return .refused
        }
        if !rowNetworks.isEmpty, let network = station.network, !rowNetworks.contains(network) { return .refused }
        return .station(ids: station.ids)
    }

    func answer(for sign: LiveTVGuideStationIndex.CallSign, rowNetworks: Set<String>) -> Answer {
        guard knownBases.contains(sign.base) else { return .unknown }
        if let station = stations[sign.full]?.first,
           rowNetworks.isEmpty || station.network == nil || rowNetworks.contains(station.network!) {
            return .station(ids: station.ids)
        }
        if sign.full == sign.base, !rowNetworks.isEmpty, let subs = subchannelsByBase[sign.base] {
            let matching = subs.filter { $0.network.map(rowNetworks.contains) == true }
            if matching.count == 1 { return .station(ids: matching[0].ids) }
        }
        return .refused
    }

    func localMarketAnswer(words: [String], rowNetworks: Set<String>) -> Answer {
        guard rowNetworks.count == 1, let network = rowNetworks.first, !localsByNetworkCity.isEmpty else { return .unknown }
        var placeWords: [String] = []
        for word in words {
            if LiveTVCallSignData.networks[word] == network { continue }
            if word == "the" && network == "cw" { continue }
            if word.first?.isNumber == true && word.allSatisfy(\.isNumber) { continue }
            if LiveTVCallSignData.localMarketFillerWords.contains(word) { continue }
            placeWords.append(word)
        }
        guard !placeWords.isEmpty else { return .unknown }
        if placeWords.count >= 2, let last = placeWords.last, last.utf8.count == 2,
           last.utf8.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }) {
            let city = placeWords.dropLast().joined(separator: " ")
            if let ids = localsByNetworkCityState["\(network)|\(city)|\(last)"] {
                return .station(ids: ids)
            }
        }
        let city = placeWords.joined(separator: " ")
        if let states = statesByCity[city], states.count > 1 { return .refused }
        if let ids = localsByNetworkCity["\(network)|\(city)"] { return .station(ids: ids) }
        return .unknown
    }

    var stationCount: Int { stations.values.reduce(0) { $0 + $1.count } }
}

enum LiveTVCallSignData {
    static let feedRank: [String: Int] = ["HD": 0, "": 1, "SD": 2, "East": 3]

    static let networks: [String: String] = [
        "abc": "abc", "nbc": "nbc", "cbs": "cbs", "fox": "fox", "cw": "cw", "pbs": "pbs", "ion": "ion",
        "mnt": "mnt", "mynetworktv": "mnt", "mynetwork": "mnt",
        "telemundo": "telemundo", "univision": "univision", "uni": "univision", "unimas": "unimas",
        "metv": "metv", "estrella": "estrella", "antenna": "antenna", "cozi": "cozi", "charge": "charge", "localish": "localish"
    ]

    static let fillerWords: Set<String> = ["hd", "uhd", "fhd", "sd", "4k", "tv", "news", "my", "raw", "us"]
    static let localMarketFillerWords: Set<String> = ["hd", "uhd", "fhd", "sd", "4k", "8k", "raw", "us"]

    struct LocalMarket: Sendable {
        let network: String
        let city: String
        let state: String
    }

    static func localMarket(inDisplayName name: String) -> LocalMarket? {
        guard let open = name.firstIndex(of: "("),
              let close = name[name.index(after: open)...].firstIndex(of: ")"),
              callSign(ofToken: String(name[name.index(after: open)..<close]), bracketed: true) != nil else { return nil }
        let label = name[..<open].trimmingCharacters(in: .whitespaces)
        let labelWords = LiveTVGuideStationIndex.words(of: label)
        let network: String?
        if labelWords.count == 1 {
            network = networks[labelWords[0]]
        } else if labelWords == ["the", "cw"] {
            network = "cw"
        } else {
            network = nil
        }
        guard let network else { return nil }
        let afterClose = name[name.index(after: close)...]
        guard let comma = afterClose.firstIndex(of: ",") else { return nil }
        let cityWords = LiveTVGuideStationIndex.words(of: String(afterClose[..<comma]))
        guard !cityWords.isEmpty else { return nil }
        let afterComma = LiveTVGuideStationIndex.words(of: String(afterClose[afterClose.index(after: comma)...]))
        guard let state = afterComma.first, state.utf8.count == 2,
              state.utf8.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }) else { return nil }
        return LocalMarket(network: network, city: cityWords.joined(separator: " "), state: state)
    }

    static func networks(inWords words: [String]) -> Set<String> {
        var found = Set<String>()
        for word in words { if let network = networks[word] { found.insert(network) } }
        return found
    }

    static func network(inDisplayName name: String) -> String? {
        guard let open = name.firstIndex(where: { $0 == "(" || $0 == "[" }) else { return nil }
        let label = name[..<open].trimmingCharacters(in: .whitespaces)
        if !label.isEmpty, !label.contains(where: \.isWhitespace), let key = LiveTVGuideStationIndex.key(of: label) {
            return networks[key] ?? key
        }
        return LiveTVGuideStationIndex.words(of: label).lazy.compactMap { networks[$0] }.first
    }

    struct IDParts {
        let stem: String
        let feed: String?
        let isUS: Bool
    }

    static func idParts(of id: String) -> IDParts? {
        var text = Substring(id.trimmingCharacters(in: .whitespacesAndNewlines))
        var feed: String?
        if let at = text.firstIndex(of: "@") {
            feed = String(text[text.index(after: at)...])
            text = text[..<at]
        }
        guard !text.isEmpty else { return nil }
        let isUS = text.lowercased().hasSuffix(".us")
        return IDParts(stem: String(text), feed: feed, isUS: isUS)
    }

    static func callSign(inDisplayName name: String) -> LiveTVGuideStationIndex.CallSign? {
        var current = ""
        var inside = false
        for character in name {
            switch character {
            case "(", "[": inside = true; current = ""
            case ")", "]":
                if inside, let sign = callSign(ofToken: current, bracketed: true) { return sign }
                inside = false
            default: if inside { current.append(character) }
            }
        }
        return nil
    }

    static func callSign(ofStationID stem: String) -> LiveTVGuideStationIndex.CallSign? {
        let name = stem.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? stem
        if name.reversed().prefix(while: \.isNumber).count <= 1, let sign = callSign(ofToken: name, bracketed: false) { return sign }
        let bytes = Array(name.utf8)
        var end = bytes.count
        while end > 0, isDigit(bytes[end - 1]) { end -= 1 }
        let digits = bytes[end...]
        guard !digits.isEmpty, end >= 3 else { return nil }
        var letters = String(decoding: bytes[..<end], as: UTF8.self).uppercased()
        var suffix = ""
        if letters.count >= 5, let found = ["TV", "DT", "LD", "CD", "LP"].first(where: letters.hasSuffix) {
            suffix = found
            letters.removeLast(2)
        }
        if letters.count == 6, isDigit(Array(letters.utf8)[1]), letters.hasSuffix("D") { letters.removeLast() }
        guard let base = callSignBase(letters) else { return nil }
        let lowPower = suffix == "LD" || suffix == "CD" || suffix == "LP"
        let subchannel: Int
        if digits.count == 1 {
            let translator = base.utf8.dropFirst().first.map(isDigit) == true
            guard suffix == "DT" || lowPower || translator, let value = Int(String(decoding: digits, as: UTF8.self)) else { return nil }
            subchannel = value
        } else {
            subchannel = Int(String(decoding: digits.suffix(1), as: UTF8.self)) ?? 1
        }
        return makeSign(identity: lowPower ? base + suffix.lowercased() : base, subchannel: subchannel)
    }

    static func callSign(ofToken token: String, bracketed: Bool) -> LiveTVGuideStationIndex.CallSign? {
        let upper = token.trimmingCharacters(in: .whitespaces).uppercased()
        let bytes = Array(upper.utf8)
        let blocked = bracketed ? LiveTVGuideStationData.notCallSigns : LiveTVGuideStationData.unbracketedNotCallSigns
        guard bytes.count >= 3, bytes.count <= 12, bytes[0] == 0x4B || bytes[0] == 0x57,
              !blocked.contains(upper) else { return nil }
        let lead = bytes.count > 3 && isDigit(bytes[1]) && isDigit(bytes[2]) ? 3 : 1
        for count in [3, 2] where lead + count <= bytes.count {
            guard bytes[lead..<(lead + count)].allSatisfy(isLetter) else { continue }
            let base = String(decoding: bytes[..<(lead + count)], as: UTF8.self).lowercased()
            if let sign = readRest(bytes[(lead + count)...], base: base, bracketed: bracketed) { return sign }
        }
        return nil
    }

    private static func readRest(_ rest: ArraySlice<UInt8>, base: String, bracketed: Bool) -> LiveTVGuideStationIndex.CallSign? {
        guard !rest.isEmpty else { return makeSign(identity: base, subchannel: 1) }
        var text = String(decoding: rest, as: UTF8.self)
        let separated = text.hasPrefix("-") || text.hasPrefix(".")
        if separated { text.removeFirst() }
        func subchannel(_ value: Substring) -> Int? {
            guard !value.isEmpty, value.count <= 2, value.allSatisfy(\.isNumber) else { return nil }
            return Int(value)
        }
        if separated {
            if ["TV", "DT", "D"].contains(text) { return makeSign(identity: base, subchannel: 1) }
            if let value = subchannel(Substring(text)) { return makeSign(identity: base, subchannel: value) }
            if text.hasPrefix("D"), let value = subchannel(text.dropFirst(text.hasPrefix("DT") ? 2 : 1)) {
                return makeSign(identity: base, subchannel: value)
            }
            for kind in ["LD", "LP", "CD", "CA"] where text.hasPrefix(kind) {
                let tail = text.dropFirst(2)
                if tail.isEmpty { return makeSign(identity: base + kind.lowercased(), subchannel: 1) }
                if let value = subchannel(tail) { return makeSign(identity: base + kind.lowercased(), subchannel: value) }
            }
            return nil
        }
        if text.hasPrefix("DT") {
            let tail = text.dropFirst(2)
            if tail.isEmpty { return bracketed ? makeSign(identity: base, subchannel: 1) : nil }
            return subchannel(tail).map { makeSign(identity: base, subchannel: $0) }
        }
        if bracketed, let value = subchannel(Substring(text)) { return makeSign(identity: base, subchannel: value) }
        return nil
    }

    private static func makeSign(identity: String, subchannel: Int) -> LiveTVGuideStationIndex.CallSign {
        .init(full: subchannel <= 1 ? identity : identity + "dt\(subchannel)", base: identity)
    }

    private static func callSignBase(_ letters: String) -> String? {
        let bytes = Array(letters.utf8)
        guard bytes.count >= 3, bytes.count <= 6, bytes[0] == 0x4B || bytes[0] == 0x57 else { return nil }
        if bytes.count >= 5, isDigit(bytes[1]), isDigit(bytes[2]) {
            guard bytes[3...].allSatisfy(isLetter), bytes.count - 3 <= 3 else { return nil }
        } else {
            guard bytes[1...].allSatisfy(isLetter), bytes.count <= 4 else { return nil }
        }
        let base = letters.lowercased()
        return LiveTVGuideStationData.notCallSigns.contains(letters) ? nil : base
    }

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }
    private static func isLetter(_ byte: UInt8) -> Bool { byte >= 0x41 && byte <= 0x5A }
}
